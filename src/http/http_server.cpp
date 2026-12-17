#include "socket_util.h"
#include "http_util.h"
#include <cstdio>
#include <cstring>
#include <cerrno>
#include <iostream>

#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

// 网站根目录（index.html 所在位置）。
// 相对当前工作目录：要求从项目根目录启动服务器（./build/httpd），静态文件在 www/ 下。
// 注意：这是临时写法，T10「配置化」会把它改成 --root 参数；写死在源码里的绝对路径已经去掉。
static const char* kRootDir = "www";

// send 不保证一次把 len 个字节全发出去（尤其是大文件、发送缓冲区满的时候），
// 必须循环到写完为止，否则客户端收到的响应会缺一段，wrk 就会记成 read error。
static bool send_all(int fd, const char* buf, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, buf + sent, len - sent, 0);
        if (n > 0) {
            sent += static_cast<size_t>(n);
            continue;
        }
        if (n == -1 && errno == EINTR) continue; // 被信号打断，重试
        return false;                            // 对端已关闭 / 连接被重置
    }
    return true;
}

// 处理单个客户端的HTTP请求（在工作线程里执行，结束时由它负责关闭 fd）
void handle_client_request(int client_socket) {
    // 防慢客户端：2 秒内收不到数据就放弃，避免一个 worker 被永久占住
    struct timeval tv;
    tv.tv_sec = 2;
    tv.tv_usec = 0;
    setsockopt(client_socket, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    // 请求报文可能分多个 TCP 分片到达，读到 "\r\n\r\n" 才算拿到完整请求头。
    // 原来只 recv 一次就解析，拿到空缓冲区时 url 为空 → fopen("") 失败 → 一律 404。
    char buff[4096] = { 0 };
    int used = 0;
    bool got_header = false;

    while (used < static_cast<int>(sizeof(buff)) - 1) {
        ssize_t n = recv(client_socket, buff + used, sizeof(buff) - 1 - used, 0);
        if (n == 0) break;  // 对端主动关闭
        if (n < 0) {
            if (errno == EINTR) continue;
            break;          // 超时或出错
        }
        used += static_cast<int>(n);
        buff[used] = '\0';
        if (strstr(buff, "\r\n\r\n") != nullptr) {
            got_header = true;
            break;
        }
    }

    if (!got_header) { // 没收到完整请求头，直接断开
        close(client_socket);
        return;
    }

    // 提取URL
    char url[256] = { 0 };
    if (!parse_http_url(buff, url, sizeof(url))) {
        close(client_socket);
        return;
    }

    // 将URL映射为文件路径
    char filename[512] = { 0 };
    if (strcmp(url, "/") == 0) {
        // 只有"/"就返回index.html
        snprintf(filename, sizeof(filename), "%s/index.html", kRootDir);
    }
    else if (strstr(url, "..") != nullptr) {
        // 挡住 /../../etc/passwd 这类路径穿越，直接按"文件不存在"处理
        filename[0] = '\0';
    }
    else {
        // url 自带开头的"/"，直接拼在根目录后面
        snprintf(filename, sizeof(filename), "%s%s", kRootDir, url);
    }

    // 以只读二进制形式打开文件
    FILE* fp = (filename[0] == '\0') ? NULL : fopen(filename, "rb");

    if (fp == NULL) {
        // 文件不存在，发送404。
        // 长度必须用 strlen 算：原来写死 20，而这条字符串实际 26 字节，响应被截断了一半。
        const char* not_found =
            "HTTP/1.1 404 Not Found\r\n"
            "Content-Length: 0\r\n"
            "Connection: close\r\n"
            "\r\n";
        send_all(client_socket, not_found, strlen(not_found));
        close(client_socket);
        return;
    }

    // 计算文件长度
    fseek(fp, 0, SEEK_END);
    long filelen = ftell(fp);
    fseek(fp, 0, SEEK_SET);

    // 构造并发送响应头。
    // Connection: close 很关键——告诉客户端"响应完就断开"，客户端才不会挂在连接上等下一个响应
    // （项目里每条连接只处理一个请求，不发这个头，客户端就会把正常关闭当成 read error）。
    char header[256] = { 0 };
    int hlen = snprintf(header, sizeof(header),
        "HTTP/1.1 200 OK\r\n"
        "Content-Length: %ld\r\n"
        "Connection: close\r\n"
        "\r\n", filelen);

    bool ok = send_all(client_socket, header, static_cast<size_t>(hlen));

    // 分段读取文件并发送
    if (ok) {
        char filebuf[4096];
        size_t nread;
        while ((nread = fread(filebuf, 1, sizeof(filebuf), fp)) > 0) {
            if (!send_all(client_socket, filebuf, nread)) {
                ok = false;
                break;
            }
        }
    }

    fclose(fp);

    // 关闭 fd：worker 是这条连接的最后使用者。
    // close 之后内核会自动把这个 fd 从 epoll 的关注列表里摘掉，不需要额外的 EPOLL_CTL_DEL。
    (void)ok;
    close(client_socket);
}

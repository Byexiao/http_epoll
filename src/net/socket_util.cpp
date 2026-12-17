#include "socket_util.h"
#include <cstddef>

int create_listen_socket(uint16_t port) {
    int listen_socket = socket(AF_INET, SOCK_STREAM, 0);
    if (listen_socket == -1) {
        //创建失败
        return -1;
    }

    // 设置端口复用，避免程序终止后端口占用导致重启失败
    int opt = 1;
    setsockopt(listen_socket, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

    struct sockaddr_in local;
    local.sin_family = AF_INET;
    local.sin_port = htons(port);
    local.sin_addr.s_addr = INADDR_ANY;

    if (bind(listen_socket, (struct sockaddr*)&local, sizeof(struct sockaddr_in)) == -1) {
        close(listen_socket);
        return -1;
    }

    // backlog 决定"已完成三次握手但还没被 accept"的排队长度。
    // 原来写 10：并发压测（wrk -c50 以上）时队列一满，内核直接丢 SYN，
    // 客户端侧看到的是 connect reset —— 这是容量问题不是 bug，但没必要留着。
    // backlog 大于压测并发数即可（wrk 官方也这么建议），512 足够小打小闹。
    if (listen(listen_socket, 512) == -1) {
        close(listen_socket);
        return -1;
    }

    // 将监听套接字设为非阻塞
    fcntl(listen_socket, F_SETFL, O_NONBLOCK);

    return listen_socket;
}
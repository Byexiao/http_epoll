#include <iostream>
#include "http_server.h"
#include "socket_util.h"
#include "thread_pool.h"
#include <cstddef>
#include <cerrno>
#include <csignal>
#include <utility>

#include <sys/epoll.h>
#include <fcntl.h>
#include <unistd.h>

using namespace std;

// 退出标志：信号处理函数里只能碰 volatile sig_atomic_t 这类东西，不能加锁/分配内存。
static volatile sig_atomic_t g_stop = 0;
static void on_stop_signal(int) { g_stop = 1; }

int main() {
    // 客户端中途断开时，内核会给我们的 send 发 SIGPIPE，默认动作是直接杀死整个进程。
    // 并发压测里这几乎必然发生，必须忽略掉，让 send 以 -1 + EPIPE 的形式反馈，由代码自己处理。
    signal(SIGPIPE, SIG_IGN);

    // 优雅退出：把 SIGINT/SIGTERM 变成标志位，主循环下一次醒来时自己收摊。
    // 配合下面 epoll_wait 的 500ms 超时使用：不需要 self-pipe 那套额外 fd，
    // 代价只是空闲时每 500ms 醒一次（可忽略），换来一条确定的退出路径。
    signal(SIGINT, on_stop_signal);
    signal(SIGTERM, on_stop_signal);

    int listen_socket = create_listen_socket(8080);
    if (listen_socket == -1) {
        cerr << "Failed to create listen socket" << std::endl;
        return -1;
    }

    // 创建 epoll 实例
    int epfd = epoll_create1(0);
    if (epfd == -1) {
        cerr << "Failed to create epoll" << std::endl;
        close(listen_socket);
        return -1;
    }

    // 注册监听套接字
    struct epoll_event ev;
    ev.events = EPOLLIN; // 水平触发模式（LT）简单且不易丢失数据
    ev.data.fd = listen_socket;
    epoll_ctl(epfd, EPOLL_CTL_ADD, listen_socket, &ev);

    struct epoll_event events[1024]; // 就绪列表

    // 启动时创建固定大小的线程池
    // 默认 8；允许编译期覆盖（-DPOOL_THREADS=1）专门用来做对照实验：
    // 同一个 wrk 命令分别打 pool(8) 和 pool(1)，吞吐倍数≈8 才能证明"是池在扛并发"。
#ifndef POOL_THREADS
#define POOL_THREADS 8
#endif
    ThreadPool pool(POOL_THREADS);

    while (!g_stop) {
        // 等到事件发生，或 500ms 到点回来检查退出标志（-1 永久阻塞会没有退出路径）
        int n = epoll_wait(epfd, events, 1024, 500);
        if (n < 0) {
            // 被信号打断是正常现象，重来一次即可
            if (errno == EINTR) continue;
            cerr << "epoll_wait failed" << std::endl;
            break;
        }
        if (n == 0) continue; // 只是超时，回去看一眼 g_stop

        for (int i = 0; i < n; ++i) {
            // 判断当前触发事件的文件描述符是不是监听套接字
            if (events[i].data.fd == listen_socket) {
                // 情况A：有新客户端连接上来。
                // 用循环把 accept 队列一次清空——一次事件可能对应多个排队中的连接，
                // 只 accept 一个会让新连接在高并发下越积越多。
                for (;;) {
                    int client_fd = accept(listen_socket, NULL, NULL);
                    if (client_fd == -1) break; // EAGAIN：队列已空

                    // 注意：这里不要再设 O_NONBLOCK。
                    // 工作线程需要阻塞式 recv 才能把请求读完整；设成非阻塞会让它立刻拿到 EAGAIN，
                    // 缓冲区是空的 → URL 解析失败 → 一律返回 404。

                    // EPOLLONESHOT：这个 fd 被派发一次后就自动从"可读"里失效，
                    // 避免同一个连接同时触发多次事件、被几个 worker 同时 read。
                    // 本项目一条连接只处理一个请求，worker 处理完直接 close，所以无需重新 arm。
                    struct epoll_event client_ev;
                    client_ev.events = EPOLLIN | EPOLLONESHOT;
                    client_ev.data.fd = client_fd;
                    if (epoll_ctl(epfd, EPOLL_CTL_ADD, client_fd, &client_ev) == -1) {
                        close(client_fd);
                    }
                }
            }
            else {
                // 情况B：某个老连接发送了HTTP请求 → 把 fd 丢给线程池
                // 关键：主线程绝不能在这里 close(client_fd)。
                // fd 的关闭权归 worker（只有它知道请求何时读完、响应何时写完），
                // 提前关闭会让 worker 操作一个已经失效、甚至被新连接复用的 fd 号。
                // epoll_event::data 是 packed union，直接把它的字段当左值引用会报
                // "cannot bind packed field ... to int&"，所以先拷到普通 int。
                int client_fd = events[i].data.fd;
                // 用 std::move 让参数按值入池：否则 std::bind 会保存对局部变量的引用，
                // 这里 client_fd 是循环内的栈变量，出了这轮就失效了（悬空引用）。
                pool.enqueue(handle_client_request, std::move(client_fd));
            }
        }
    }

    // 收摊顺序：先不再接新连接（关 listen），再关 epoll；已经在跑的连接由 worker 自己 close。
    // 退出 while 后 pool 的析构（RAII）会 join 全部 worker，队列里的任务会被排空再退出。
    close(listen_socket);
    close(epfd);
    return 0;
}

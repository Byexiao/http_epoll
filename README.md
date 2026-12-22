# Http_epoll

![ci](https://github.com/Byexiao/http_epoll/actions/workflows/ci.yml/badge.svg)

零第三方依赖的高并发静态文件 HTTP 服务器：**单线程 epoll(LT) + 固定大小线程池**，C++14 / Linux，核心约 480 行。
实测 **6.7 万 req/s**（wrk，4 核 VM，短连接，200 B 响应）；1 MB 重负载下 pool(8) 是 pool(1) 的 **1.89 倍**——瓶颈在主线程 accept 与 I/O 带宽，不在线程池。

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build -j
./build/httpd          # 在项目根目录执行：监听 8080，静态根目录 www/
```

**亮点**：epoll(LT) + `EPOLLONESHOT` 保证同一连接不被两个 worker 同时读写 · 线程池复用 + RAII 优雅停机 · 定位并修复 fd use-after-close、重复派发 404、SIGPIPE 三类真实并发缺陷 · 一套可复现的压测方法论（单测 → 阶梯扫描 → A/B 对照 → 占满法）。

为什么做它：把 Linux 网络编程里最容易含糊的几件事——epoll 的事件语义、fd 的生命周期归属、并发下的 use-after-close——用可测量、可复现的方式搞清楚，而不是"再造一个 Nginx"。

## 设计要点

- **单线程 epoll(LT) + EPOLLONESHOT 分发**：一次事件只派发一次，从机制上排除"同一个连接被两个 worker 同时读写"。
- **固定大小线程池**（条件变量 + 任务队列 + `packaged_task/future`），线程复用、RAII 优雅停机。
- **定位并修复了三类真实并发缺陷**：fd use-after-close、重复派发导致的 404、以及未忽略 `SIGPIPE` 导致进程被杀。修复前后有 wrk 数据对比。
- **一套可复现的压测方法论**：单元测试 → 阶梯并发扫描找拐点 → 池大小 A/B 对照 → 占满法证明并发度。测试脚本随仓库附带。

## 架构

```mermaid
flowchart LR
    A[accept 循环<br/>一次清空排队连接] --> B[epoll_ctl ADD<br/>EPOLLIN + EPOLLONESHOT]
    B --> C{epoll_wait}
    C -->|listen fd 可读| A
    C -->|client fd 可读| D[ThreadPool.enqueue]
    D --> E[worker: recv 直到 CRLFCRLF]
    E --> F[解析 URL → fopen]
    F --> G[send_all 响应头 + 文件]
    G --> H[close fd]
```

两条关键约定，也是这个项目最想表达的设计：

1. **fd 的关闭权只属于 worker**。主线程派发完就撒手，绝不 `close`——否则 worker 会操作一个已失效、甚至被新连接复用的 fd 号。
2. **响应头必带 `Connection: close`**。一条连接只处理一个请求，客户端不会挂在连接上等下一个响应。

## 快速开始

```bash
sudo apt install -y build-essential cmake curl
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j
./build/httpd                      # 在项目根目录执行；监听 8080，静态根目录 www/
curl -v http://127.0.0.1:8080/
```

单元测试与压测：

```bash
ctest --test-dir build -V --output-on-failure   # 线程池 9 个用例
bash tests/pool_http_test.sh                    # 并发度验证（占满法，不依赖多核）
bash tests/wrk_pool_test.sh 5                   # 阶梯扫描 + pool(8)/pool(1) 对照
```

worker 数不用改源码，编译期可覆盖：`cmake -S . -B build -DPOOL_THREADS=1`，或直接 `./build/httpd_p1`。

## 测试结果

线程池单元测试（`ctest`，Windows/MinGW 与 Ubuntu 均通过）：

```
PASS=8  FAIL=0
T1 future 返回正确结果        T2 工作线程数 = N        T3 线程复用（500 任务线程不增长）
T4 1000 个任务无丢失          T5 future<void> 阻塞到完成  T6 任务异常经 future 抛出
T7 析构排空队列且不死锁        T8 多生产者并发提交无竞态
T9 [INFO] threads=0 时任务永不执行 —— 已知缺陷，复现而非掩盖
```

压测：wrk，4 核 Ubuntu 22.04 虚拟机，loopback，响应 200 B（`index.html`），短连接。

| 并发 | 吞吐 (req/s) | 平均延迟 | P99 | 非 2xx | socket 错误 |
|---|---|---|---|---|---|
| 1 | 12 208 | 76.6 µs | 121.8 µs | 0 | 0 |
| 2 | 25 758 | 79.3 µs | 197.6 µs | 0 | 0 |
| 4 | 41 816 | 89.2 µs | 224.5 µs | 0 | 0 |
| 8 | 54 309 | 102.3 µs | 295.9 µs | 0 | 0 |
| 16 | 60 209 | 136.3 µs | 583.0 µs | 0 | 0 |
| 32 | 58 939 | 249.7 µs | 1.29 ms | 0 | 0 |
| 64 | 58 508 | 479.6 µs | 3.94 ms | 0 | 0 |

长跑 20 s（c=8）：线程数恒为 9（1 主 + 8 worker）、fd 峰值 14 后回落到 5、结束后仍正常响应 → 无泄漏、无绕开线程池开线程。

### 重负载对照：1 MB 文件（worker 真正出力）

小文件场景每个请求只有 ~15 µs 真工作量，8 个 worker 之间的差别被 accept 掩盖。换成 1 MB 响应体，池大小才看得出来：

| 版本 | 吞吐（1 MB/req） | 折算带宽 | 非 2xx |
|---|---|---|---|
| pool(8) | 4 396.9 req/s | 4.29 GB/s | 0 |
| pool(1) | 2 320.8 req/s | 2.27 GB/s | 0 |

倍数 **1.89x**，接近 2x 但没到，原因可量化：4.29 GB/s 的响应体吞吐已接近 4 核 VM 的 loopback + 内存拷贝上限——单线程 pool(1) 也有 2.27 GB/s。**这轮实验的边界是 I/O 带宽，不是线程数**。

> 数据口径说明：两次实跑（12-14 与 12-21）的基线有约 15% 漂移（c=32：58.9k → 67.3k，拐点从 c=16 后移到 c=32），来自 VM 负载与 CPU 频率差异。T13 的终稿矩阵会在同一次会话内一次跑完，不混用两批数据。

## 性能分析：瓶颈在哪

**吞吐在 6~6.7 万 req/s 封顶，拐点在 c=16~32，之后延迟线性上升而吞吐不动。** 这是排队特征，不是抖动。

再做一次对照实验（同样 c=8，只换 worker 数）：

| 版本 | 吞吐 | 平均延迟 |
|---|---|---|
| pool(8) | 54 309 | 102.3 µs |
| pool(1) | 60 403 | 101.1 µs |

**1 个 worker 和 8 个 worker 打平**，说明这个负载下的天花板不在线程池，而在**单线程的 accept + epoll_ctl + 每请求一次 TCP 建连**（响应带 `Connection: close`，wrk 每个请求都要重连）。换句话：当前架构下线程池"正确但不是瓶颈"，继续加大池子没有收益。

这个结论直接决定了下一步做什么（见 Roadmap）：不是加线程，而是**把连接生命周期从 worker 里拿出来**——keep-alive + 非阻塞写 + `EPOLLOUT` 写缓冲，让 worker 只做"解析 + 读文件"这类真正的计算任务。

## 设计取舍

| 决策 | 收益 | 代价 |
|---|---|---|
| 一连接一 worker（阻塞收发） | 实现简单，状态机几乎为零 | 在飞请求上限 = worker 数；慢客户端最多占用 worker 2 s（`SO_RCVTIMEO`） |
| 短连接 + `Connection: close` | 不需要连接复用状态与超时管理 | 每请求一次握手，吞吐天花板约 6 万 |
| `EPOLLONESHOT` | 同一 fd 永不被两个 worker 同时处理 | 需要重新 arm；本项目一连接一请求，故无需 |
| 线程池无界队列 | 不丢任务 | 没有背压，过载时延迟线性恶化 |
| 2 s 接收超时 | 一个慢客户端不会永久占死 worker | 正常但极慢的请求会被误杀 |

## 踩过的坑（现象 → 根因 → 修法）

1. **wrk 报 `read 3163, write 12`、非 2xx 74 个** → 主线程在 `enqueue` 后立刻 `close(fd)`，worker 操作的是已被复用的 fd 号（use-after-close）→ 删除主线程的 `close`，关闭权归 worker。
2. **所有非 `/` 请求一律 404** → client fd 被设成 `O_NONBLOCK` 且没有 `EPOLLONESHOT`，worker 单次 `recv` 拿到 `EAGAIN`、缓冲区为空 → 改阻塞读 + `EPOLLONESHOT`，并循环读到 `\r\n\r\n`。
3. **404 响应被截断** → `send` 长度写死 20，实际 26 字节 → 改用 `strlen`。
4. **编译报 `cannot bind packed field ... to int&`** → `epoll_event::data` 是 packed union，不能直接绑定非 const 左值引用 → 先拷贝到普通 `int`，再 `std::move` 入池（否则 `std::bind` 会存悬空引用）。
5. **压测中途进程直接消失** → 客户端断开触发 `SIGPIPE`，默认动作是杀进程 → `signal(SIGPIPE, SIG_IGN)`，让 `send` 以 `-1/EPIPE` 反馈。

## 已知限制与 Roadmap

- [x] `listen` backlog 10 → 512（并发连接数超过它就会出现 connect reset）
- [x] SIGINT/SIGTERM 优雅退出（标志位 + 500 ms 睡眠超时，无需 self-pipe）
- [x] 目录分层：`src/core|net|http` + `www/` 静态根目录，`kRootDir` 不再写死绝对路径
- [ ] keep-alive + 非阻塞写 + `EPOLLOUT` 写缓冲 —— **下一步，预期吞吐翻倍并让池真正成为瓶颈**
- [ ] `sendfile`/`mmap` 零拷贝，降低大文件传输的 CPU 占用
- [ ] 端口 / 根目录配置化，日志分级
- [ ] `threads=0` 兜底、请求头状态机化、HEAD/MIME 支持

详细排期、每步操作命令与验收标准见 [`TASKS.md`](TASKS.md)（文字版）或 [`docs/PLAN_30D.html`](docs/PLAN_30D.html)（可勾选的交互版）；构建与单测每条命令的解读见 [`docs/T01-walkthrough.md`](docs/T01-walkthrough.md)。

## 目录结构

```
.
├── src/
│   ├── main.cpp                 # epoll 主循环：accept → 派发 → 优雅退出
│   ├── core/thread_pool.h/.cpp  # 线程池（模板 enqueue，任务队列 + 条件变量）
│   ├── net/socket_util.h/.cpp   # listen socket（SO_REUSEADDR、backlog、非阻塞）
│   └── http/
│       ├── http_server.h/.cpp   # worker：读请求、解析 URL、读文件、发响应
│       └── http_util.h/.cpp     # 请求行解析
├── www/index.html        # 静态根目录（启动时要在项目根目录，kRootDir = "www"）
├── tests/
│   ├── thread_pool_test.cpp     # 9 个单元用例
│   ├── pool_http_test.sh        # 并发度验证（占满法）
│   ├── wrk_pool_test.sh         # 阶梯扫描 + A/B 对照
│   └── integration_test.sh      # 端到端正确性
├── docs/
│   ├── T01-walkthrough.md            # 构建/单测 6 条命令逐条解读
│   ├── encoding-normalization-report.md  # 编码与行尾规范化记录
│   └── PLAN_30D.html                 # 可勾选的 30 天计划表
├── .github/workflows/ci.yml      # CI：语法检查 → 构建 → 单测 → 冒烟 → 集成
├── .gitattributes                # 行尾规范（*.sh eol=lf）+ GitHub 语言统计过滤
├── .gitignore                    # 构建产物 / IDE / 压测临时文件
├── CMakeLists.txt                # httpd / httpd_p1 / tp_test（源文件列表在这里）
├── LICENSE                       # MIT
├── TASKS.md                      # 30 天任务清单（文字版）
├── Http_epoll.slnx / .vcxproj    # VS 2022 Linux 远程工程（IDE 用，不参与验收）
└── sync_to_ubuntu.ps1            # 整目录镜像同步到 Ubuntu 虚拟机（离线兜底）
```

加新模块的约定：新建 `src/<模块>/`，`.h/.cpp` 放一起，往 `CMakeLists.txt` 的 `CORE_SOURCES` 追加一行；
若该模块被其他文件 `#include`，再把目录加进 `HTTP_INCLUDE_DIRS`（头文件按短名包含，如 `#include "thread_pool.h"`）。

## License

[MIT](LICENSE) © 2026 Byexiao

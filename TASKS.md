# TASKS.md —— 一个月求职化收尾清单

> 用法：从上往下做，`[ ]` 打勾即完成。每个任务都给了**具体命令**和**验收标准**，  
> 验收不过就不要进入下一个任务 —— 求职项目最怕"看起来做了"。
>
> 目标不是加功能，而是产出三样东西：**能跑的程序、可复现的数据、讲得清的取舍**。
>
> 带勾选框的可交互版本：`docs/PLAN_30D.html`（浏览器打开，进度存在本机）。本文件是同一份清单的文字版，适合跟着 git 走。

---

## 当前进度（2026-12-21）

| 任务 | 状态 | 证据 |
|---|---|---|
| T01 构建 + 单测 | ✅ | `ctest` → `PASS=8 FAIL=0`；`httpd` / `httpd_p1` / `tp_test` 三个产物 |
| T01b 目录分层 | ✅ | `src/{core,net,http}` + `www/`；Ubuntu 上 `ctest` 全绿，集成测试 10/10 |
| T02 大文件对照 | ✅ | README「重负载对照」：1.89x + 带宽上限的量化解释 |
| T03 优雅退出 | ✅ | 集成测试 E1 PASS（SIGINT 后 1 s 内退出、端口释放） |
| T04 git + GitHub | ✅ | https://github.com/Byexiao/http_epoll （25 文件，无构建产物） |
| T05 GitHub Actions CI | ✅ | run #1 绿勾；README 徽章 `ci - passing` |
| T15 仓库收尾 | ✅ | tag `v1.0` 已推送；README 首屏压到 15 行；本地 `bin/` `obj/` 已删 |

> W1 已收口。VM 侧已切换为 `git clone`（`~/projects/Http_epoll`，分支 `main`，工作区干净；旧目录留作 `Http_epoll.tarsync.bak`）。`sync_to_ubuntu.ps1` 保留为离线兜底。

---

## 0. 总览

| 编号   | 任务                                      | 周次 | 预估   | 验收（一句话）                                   |
| ---- | --------------------------------------- | -- | ---- | ----------------------------------------- |
| T01  | 同步代码并跑通 CMake 构建 + 单测                   | W1 | 0.5h | `ctest` 输出 `PASS=8 FAIL=0`                |
| T01b | 目录分层 `include/ src/ www/`（可选但强烈建议）      | W1 | 0.5h | `ctest` 仍全绿，`src/main.cpp` 只剩主循环          |
| T02  | 补跑阶段 4（1MB 大文件对照），数据定稿                  | W1 | 1h   | README 出现"重负载倍数 ≥2x"的真实数字                 |
| T03  | 验证优雅退出（Ctrl+C）                          | W1 | 0.2h | Ctrl+C 后进程 1s 内退出、端口释放                    |
| T04  | git 仓库初始化 + 首次推送 GitHub                 | W1 | 1h   | 远程仓库能看到代码 + `tests/` 三个脚本                 |
| T05  | GitHub Actions CI（构建 + 单测）              | W1 | 0.5h | Actions 页出现绿色勾                            |
| T06  | keep-alive：去掉 `Connection: close`，循环读请求 | W2 | 1.5d | `wrk -H "Connection: keep-alive"` 吞吐 ≥ 2x |
| T07  | 非阻塞写 + `EPOLLOUT` + 每连接写缓冲              | W2 | 2d   | 大文件并发下无部分写/阻塞                             |
| T08  | 回归压测：优化前 vs 优化后对比表                      | W2 | 0.5d | README 新增一张"改造前后"表                        |
| T09  | `sendfile` 零拷贝发文件                       | W3 | 1d   | 1MB 文件传输 CPU 占用下降，数据入表                    |
| T10  | 配置化：端口 / 根目录 / worker 数走命令行             | W3 | 0.5d | 不再硬编码 `kRootDir`，`--help` 可用              |
| T10b | 路由表 + Handler 接口（可选，扩展预留核心）             | W3 | 0.5d | `/health` 能插拔，加 handler 不改主循环             |
| T11  | 日志分级 + 访问日志                             | W3 | 0.5d | `-v` 打印请求行，默认安静                           |
| T12  | ASAN / TSAN 各跑一轮                        | W3 | 0.5d | 零报告（或报告已解释）                               |
| T13  | 终稿压测矩阵（c=1..1024、长/短连接、小/大文件）           | W4 | 1d   | 一张完整表格，无空缺                                |
| T14  | 三种并发模型对比表 + 口述稿                         | W4 | 1d   | 能脱稿讲 3 分钟                                 |
| T15  | 仓库收尾：tag v1.0、README 首屏、删构建产物           | W4 | 0.5d | 首屏 10 秒能看懂这是什么                            |

**铁律**：W1 没做完不要进 W2。T06/T07 是唯一值得动的架构改造，其余都是配套。

---

## W1｜收尾与工程化（必须当周结束）

### T01 同步 + 构建 + 单测

```powershell
# Windows PowerShell（把本地改动推到 Ubuntu 虚拟机）
# 同步脚本已改为「整目录打包 + 排除构建产物」，CMakeLists.txt / README / docs / 以后新增的目录都会自动带上
cd D:\CppProject\Http_epoll
powershell -ExecutionPolicy Bypass -File .\sync_to_ubuntu.ps1
```

```bash
# Ubuntu
cd ~/projects/Http_epoll
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j4
ctest --test-dir build -V
```

- 验收：`tp_test` 打印 `PASS=8 FAIL=0`；`build/httpd`、`build/httpd_p1` 都存在。
- 逐条解读（每条命令动了什么、输出怎么读、报错怎么判断）：[`docs/T01-walkthrough.md`](docs/T01-walkthrough.md)
- 失败排查：`cmake` 版本 <3.13 就 `sudo apt install -y cmake`；缺 `-pthread` 报错说明用了旧的手写 g++ 命令，改用 cmake。

### T01b 目录分层（代码侧已改完，只需你在 Ubuntu 上验证一遍）

新结构（头文件与对应 `.cpp` 放一起，include 用短名）：

```
src/main.cpp
src/core/thread_pool.h/.cpp
src/net/socket_util.h/.cpp
src/http/http_server.h/.cpp, http_util.h/.cpp
www/index.html
```

一次性改到位的地方：`CMakeLists.txt`（`CORE_SOURCES` + `HTTP_INCLUDE_DIRS`）、`Http_epoll.vcxproj`（路径 + 附加包含目录）、
三个测试脚本（`SRC` / `INC` / `ROOT_HTML` 三个变量）、`http_server.cpp` 的 `kRootDir`（绝对路径 → 相对 `"www"`）、README 目录结构。
**注意 `kRootDir` 现在是相对路径：服务器必须在项目根目录启动（`./build/httpd`），否则全 404。**

```bash
# 1. Windows PowerShell 同步（整目录，新目录自动带上）
#    cd D:\CppProject\Http_epoll; powershell -ExecutionPolicy Bypass -File .\sync_to_ubuntu.ps1
# 2. Ubuntu：必须重新 configure（源文件列表变了），不能只 make
cd ~/projects/Http_epoll
rm -rf build
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j4
ctest --test-dir build -V
./build/httpd & sleep 0.5; curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8080/
bash tests/integration_test.sh
```

- 验收：`ctest` 仍 `PASS=8 FAIL=0`；`curl` 返回 `200`；`integration_test.sh` 全 PASS；`ls build/httpd*` 有 `httpd` 和 `httpd_p1`。
- 常见失败：`Cannot find source file: src/...` → 没同步成功或没删 `build/` 重新 configure；
  `fatal error: socket_util.h: No such file` → `HTTP_INCLUDE_DIRS` 没生效（重新 configure）；
  全部 404 → 不在项目根目录启动（`pwd` 应是 `~/projects/Http_epoll`）。

### T02 补跑阶段 4，把 README 的数据补满

```bash
cd ~/projects/Http_epoll
bash tests/wrk_pool_test.sh 5
```

- 只关心两行：`[INFO] 吞吐在 c=? 附近就变平`（应为 8~16）、阶段 4 的 `重负载下吞吐倍数 = ?x`。
- 验收：把真实数字填进 `README.md` 的"测试结果"，**不允许留"待补"**。
- 若阶段 4 <1.4x：说明 4 核 VM 的 loopback 已到顶，就在 README 里如实写"该环境无法拉开差距"，并把它记进已知限制 —— 诚实比好看有用。

### T03 验证优雅退出（backlog 512 和 SIGINT 已改好，这里只验证）

```bash
./build/httpd &
pid=$!
kill -INT $pid          # 等价于 Ctrl+C
sleep 1; kill -0 $pid 2>/dev/null && echo "还在跑(BAD)" || echo "已退出(OK)"
ss -lntp | grep 8080 || echo "端口已释放"
```

- 验收：进程退出、端口释放、无 `kill -9` 需求。

### T04 git 仓库 + 推送

```bash
cd ~/projects/Http_epoll
git init
git add -A
git status               # 必须确认 obj/ bin/ build/ .vs/ 没被加入
git commit -m "epoll http server: single-thread reactor + thread pool, with benchmark suite"
git branch -M main
git remote add origin git@github.com:<你的账号>/http_epoll.git
git push -u origin main
```

- 前提：GitHub 已配 SSH key（`ssh -T git@github.com` 返回 successfully authenticated）。
- 验收：网页上能看到 `README.md`、`CMakeLists.txt`、`tests/*.sh`（三个脚本必须保留，这是差异化亮点）。
- 注意：若 `git status` 里有 `obj/`、`bin/`，先 `git rm -r --cached obj bin` 再提交，并确认 `.gitignore` 生效。

### T05 CI（可选但很加分）

新建 `.github/workflows/ci.yml`：

```yaml
name: ci
on: [push, pull_request]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: sudo apt-get update && sudo apt-get install -y cmake g++ apache2-utils
      - run: cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
      - run: cmake --build build -j4
      - run: ctest --test-dir build -V
```

- 验收：push 后 Actions 页出现绿色勾，README 首屏可加徽章。

---

## W2｜唯一的架构升级（最值钱的一周）

### T06 keep-alive

改哪里：`http_server.cpp`

1. 响应头把 `Connection: close` 改成 `Connection: keep-alive`。
2. 把"读一次 → 发一次 → close"改成 `while (recv 出一个完整请求) { 处理; 发响应; 若 Connection: close 则 break; }`。
3. 用 `SO_RCVTIMEO`（已有 2s）作为空闲超时，超时即 close，防止连接泄漏。
4. 注意 `EPOLLONESHOT`：keep-alive 下一条连接会处理多个请求，**处理完必须重新 arm**，否则第二个请求永远不来。

```bash
# 验证：keep-alive 生效后，单连接吞吐应明显高于短连接
wrk -t2 -c8 -d10s --latency http://127.0.0.1:8080/
```

|   |   |   |
| - | - | - |

- 验收：吞吐 ≥ 短连接基线的 2 倍；`ss -tan | grep 8080 | wc -l` 在压测中稳定不暴涨（说明连接被复用）。

### T07 非阻塞写 + `EPOLLOUT` 写缓冲

1. `accept` 后把 fd 设成 `O_NONBLOCK`（`fcntl`）。
2. 每个连接一个 `struct Conn { int fd; std::string out; size_t sent; ... }`，用 `shared_ptr` 管理。
3. worker 只做"解析 + 读文件 + 把响应塞进 `out`"，**不负责发完**。  
   |  |  |  
   | --- | --- |
4. 主线程 `send` 返回 `EAGAIN` 时保留剩余数据，注册 `EPOLLOUT | EPOLLONESHOT`，可写时继续发。

- 验收：`wrk -c64` 传 1MB 文件零 `write` 错误、零崩溃；无部分写导致的响应截断（用 `curl -o out.bin` + `md5sum` 比对）。

### T08 回归 + 对比表

```bash
bash tests/wrk_pool_test.sh 5
```

|   |   |   |   |   |
| - | - | - | - | - |

- 验收：README 新增一张表，列为 `版本 | 吞吐 | 平均延迟 | P99 | 非2xx`，行至少含 `改造前(短连接)` 与 `改造后(keep-alive)`。

---

## W3｜I/O 深度与工程性

### T09 `sendfile` 零拷贝

- 小文件(<64KB)走 `write` 拼接响应头；大文件走 `sendfile(out_fd, in_fd, &off, count)`，注意处理返回值 < count 的情况。
- 验收：1MB 文件压测下 `top` 的 `%CPU` 或 `strace -c` 的拷贝次数下降，数字进 README。

### T10 配置化

- `--port 8080 --root ./www --threads 8 --log-level info`，替换 `main.cpp` 里的 `kRootDir` 和 `socket_util.cpp` 里的端口。
- 验收：换目录跑不再全 404；`--help` 输出所有参数。

### T11 日志分级 + 访问日志

- `LOG_INFO/WARN/ERROR` 宏 + 请求行格式 `[ts] method path status bytes ms`。
- 注意：日志写 stdout 会争锁，压测时用 `--log-level warn` 关掉，否则测的是日志不是服务器。
- 验收：默认级别安静，`-v` 能看到每个请求。

### T12 消毒器一轮

```bash
cmake -S . -B build-asan -DENABLE_ASAN=ON && cmake --build build-asan -j4
./build-asan/httpd & sleep 1
bash tests/pool_http_test.sh
cmake -S . -B build-tsan -DENABLE_TSAN=ON && cmake --build build-tsan -j4
./build-tsan/tp_test
```

- 验收：无 `heap-use-after-free` / `data race` 报告；有报告就修，修不了就写进"已知限制"。

---

## W4｜定稿

### T13 终稿压测矩阵

覆盖：`c=1,8,64,256,1024` × {小文件 200B, 大文件 1MB} × {短连接, keep-alive}，每格记吞吐/平均延迟/P99/错误数。

- 验收：表格无空缺；c=1024 若出现 `connect` 错误，说明 backlog 或 `ulimit -n` 到顶，写进已知限制。

### T14 三种模型对比表 + 口述稿

对比：`一连接一线程` / `本项目（一连接一 worker + 短连接）` / `Reactor + 非阻塞 + 池`，维度：并发上限、内存/线程开销、慢客户端影响、实现复杂度、实测吞吐。

- 验收：能脱稿讲 3 分钟，且能回答这四个追问：为什么 `EPOLLONESHOT`？fd 为什么必须 worker close？6 万上限怎么证明不是池？一连接一 worker 的代价？

### T15 仓库收尾

```bash
rm -rf obj bin build build-asan build-tsan
git tag -a v1.0 -m "static file http server: 6w req/s baseline + keep-alive upgrade"
git push --tags
```

- 验收：README 首屏（前 15 行）能让人 10 秒内知道：这是什么、多快、有什么亮点、怎么跑。

---

## 扩展预留：以后加模块，只改三处

这个仓库后续还要长模块（投实习时用），所以每个任务都顺手留了插槽。目标形态：

```
Http_epoll/
├── src/
│   ├── main.cpp         # 只做：读配置 → 建 epoll → accept → 派发 → 退出
│   ├── core/            # thread_pool、config、log、timer（.h 与 .cpp 同目录）
│   ├── net/             # socket_util、epoll 封装
│   ├── http/            # 解析、序列化、静态文件 + 契约头 request/response/handler/router.h
│   └── handlers/        # ★ 新功能都落这里：static_file / health / upload / api / metrics
├── www/                 # 静态根目录
├── docs/                # PLAN_30D.html、T01-walkthrough.md、design.md
└── CMakeLists.txt       # CORE_SOURCES / HTTP_INCLUDE_DIRS，加模块只改这里
```

**加一个新模块的固定三步**（以 `/metrics` 为例）：

1. `src/handlers/metrics.h/.cpp` 实现 `void handle(const Request&, Response&)`；
2. `CMakeLists.txt` 的 `SOURCES` 追加一行；
3. `main.cpp` 注册一行 `router.add(GET, "/metrics", MetricsHandler{...})`。

不碰 epoll、不碰线程池、不碰连接状态机 —— 这就是「预留空间」的实际含义。对应的两个可选任务：**T01b**（目录分层，W1，越早做越省事）、**T10b**（路由 + Handler 接口，W3）。做完 T10b 后，`E04`（挑一个做成第二个模块）就是对这套接口是否抽干净的验收：如果它逼你改主循环，说明接口没抽对。

| 扩展点                               | 将来要加什么                     | 只改哪里                                            |
| --------------------------------- | -------------------------- | ----------------------------------------------- |
| Router + Handler                  | `/api/*`、上传、`/health`、鉴权   | 新建 handler + 注册一行                               |
| `struct Config`                   | TLS、`max_conns`、超时、缓存 TTL  | 加字段 + 加一个 `--flag`                              |
| `struct Conn`                     | 定时器回收、限流、pipelining、HTTP/2 | 连接对象加状态 + 事件循环加分支                               |
| `class Response`（内存 body / 文件 fd） | gzip、Range、chunked         | 只扩 Response 与序列化                                |
| 日志宏 + sink                        | 文件轮转、spdlog、接 `/metrics`   | 改一个 sink 实现                                     |
| 压测脚本参数化                           | 长连接、API、并发矩阵               | `measure()` 加参数，结果 append 到 `tests/results.csv` |

---

## 加分项（有余力再做，不进主线）

| 项                         | 价值                  | 风险          |
| ------------------------- | ------------------- | ----------- |
| `timerfd` 回收空闲连接          | 解决"慢客户端占 worker 2s" | 中，需要时间轮/最小堆 |
| 最大连接数 + 503 背压            | 有界队列，过载不崩           | 低           |
| `SO_REUSEPORT` 多进程        | 讲多核扩展               | 中           |
| HTTP pipelining / chunked | 协议深度                | 高，收益低       |

---

## 不要做的事

1. **不要引 libuv / Asio / muduo** —— 这些库会替你把 epoll 细节、状态机、部分写全做掉，面试一问就露。
2. **不要加 TLS / HTTP2 / 模板引擎** —— 一个月内做不完，做完了也讲不出深度。
3. **不要为了好看编数据** —— 面试官会追问"这个数怎么测的、机器什么配置"，编的数字经不起第二问。

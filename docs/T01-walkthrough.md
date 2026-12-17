# T01 逐条解读：那 6 条命令各自做了什么

> 这份文档解释的是 T01（同步 → 构建 → 单测）里 Ubuntu 侧执行的 6 条命令。
> 每条都按同一个结构写：**动了什么 → 期望输出 → 输出怎么读 → 失败怎么判断**。
> 看完你应该能回答：`cmake` 和 `cmake --build` 到底差在哪、`build/` 里那堆文件是谁生成的、`ctest` 凭什么说"通过"。

先说结论：这 6 条命令没有启动服务器、没有碰网络、也没有跑压测。它们只做一件事——**确认"这份代码能被一台干净的 Linux 用标准方式构建出来，并且线程池的行为符合预期"**。这是后面所有压测数据可信的前提。

---

## 0. 全景：6 条命令在流水线上的位置

```
main.cpp / http_server.cpp / http_util.cpp / socket_util.cpp / thread_pool.cpp
        │                                   │
        │  ① 配置（读 CMakeLists.txt，生成构建文件，不编译）      ← 第 3 条命令
        ▼
   build/Makefile  build/CMakeCache.txt  build/CMakeFiles/
        │
        │  ② 编译（.cpp → .o）  ③ 链接（.o → 可执行文件）        ← 第 4 条命令
        ▼
   build/httpd        （worker=8，日常用）
   build/httpd_p1     （worker=1，A/B 对照用）
   build/tp_test      （单测，9 个用例）
        │
        │  ④ 运行测试（起子进程跑 tp_test，看退出码）             ← 第 6 条命令
        ▼
   PASS=8  FAIL=0
```

两条 `ls` 是"检查点"，不产生任何东西：一条确认源码到了，一条确认产物出来了。

---

## 第 1 条：`cd ~/projects/Http_epoll`

**动了什么**：只改当前 shell 进程的工作目录（`~` 会展开成 `/home/dabing66`）。不做任何编译。

**为什么必须有这条**：下一条命令里的 `.`（源码目录）是相对路径。不在这个目录里执行，CMake 会报 `CMakeLists.txt not found`。

**结果**：提示符变成 `dabing66@ubuntu:~/projects/Http_epoll$`，`pwd` 也能验证。

> 小知识：`cd` 只影响当前这个终端窗口。你在 VS 的终端里 `cd` 过，另开一个 PowerShell `ssh` 进去还得重新 `cd`。

---

## 第 2 条：`ls CMakeLists.txt`

**动了什么**：纯读取，列出这一个文件。没有副作用。

**它在验证一件事**：Windows 那边 `sync_to_ubuntu.ps1` 到底有没有把构建脚本传过来。
这一步很关键，因为**上一版同步脚本的硬编码清单里根本没有 `CMakeLists.txt`**（只列了 9 个 `.cpp/.h` 和 `tests/`），所以不检查就往下走，第 3 条必然失败。

**期望输出**：

```
CMakeLists.txt
```

**失败长这样**：

```
ls: cannot access 'CMakeLists.txt': No such file or directory
```

→ 三种可能：① 当前目录不对（`pwd` 看一下）；② 同步脚本没跑成功；③ 跑了旧版脚本（看它输出里有没有 `=== sync done ===`）。

**附带收获**：这条命令顺便证明了同步是"整棵树覆盖"，所以 `README.md`、`TASKS.md`、`docs/` 也都在。你可以用 `ls` 一次看全：

```bash
ls
```

---

## 第 3 条：`cmake -S . -B build -DCMAKE_BUILD_TYPE=Release`

这条最容易误解：**它一个 `.cpp` 都不编译。**

**它做的是"配置阶段"（configure）**：读 `CMakeLists.txt`，检查编译器、检查依赖（这里是 `Threads`），然后在 `build/` 里生成一套 Makefile 之类的构建文件。

四个参数各管一件事：

| 参数 | 含义 |
|---|---|
| `-S .` | source 目录 = 当前目录（`.cpp` 和 `CMakeLists.txt` 在这） |
| `-B build` | build 目录 = `./build`。**out-of-source 构建**：所有生成物都进 `build/`，源码目录保持干净 |
| `-DCMAKE_BUILD_TYPE=Release` | 设置一个缓存变量：Release = `-O3 -DNDEBUG`，不开 `-g`。**不加这句，压测数字会明显偏低** |
| `-DXXX=YYY` | 通用写法，`-D` 就是在往 `CMakeCache.txt` 里塞变量 |

**期望输出（逐行读）**：

```
-- The CXX compiler identification is GNU 11.4.0      ← 探测到默认编译器是 g++ 11.4
-- Detecting CXX compiler ABI info
-- Detecting CXX compile features - done
-- Check for working CXX compiler: /usr/bin/c++ -- works   ← 试编了一个最小程序，能跑
-- Looking for pthread_create - found                 ← find_package(Threads) 找到了 pthread
-- Configuring done
-- Generating done
-- Build files have been written to: /home/dabing66/projects/Http_epoll/build
```

**这一步读 `CMakeLists.txt` 里的这些设置**（可以对照着看源码）：

- `cmake_minimum_required(VERSION 3.13)` —— 版本门槛；
- `CMAKE_CXX_STANDARD 14` —— 用 `-std=c++14`；
- `add_compile_options(-Wall -Wextra)` —— 编译时开警告；
- `POOL_THREADS`（默认 8）与 `ENABLE_ASAN` / `ENABLE_TSAN`（默认 OFF）—— 三个可覆盖的缓存变量；
- 三个 target：`httpd`（`POOL_THREADS=8`）、`httpd_p1`（`POOL_THREADS=1`）、`tp_test`；
- `enable_testing()` + `add_test(NAME thread_pool COMMAND tp_test)` —— 这一行就是第 6 条命令能跑起来的**唯一原因**，它把 `tp_test` 注册成了一个叫 `thread_pool` 的测试。

**生成了什么**（`ls build` 能看到）：

```
build/
├── CMakeCache.txt        # 所有变量（编译器路径、build type、POOL_THREADS…），重跑 configure 会复用它
├── CMakeFiles/           # 探测结果、编译器 id、链接命令脚本
├── Makefile              # 给 make 用的总入口（第 4 条命令就是在调它）
├── cmake_install.cmake
├── CTestTestfile.cmake   # 测试注册表：thread_pool -> ./tp_test（第 6 条命令读它）
├── httpd / httpd_p1 / tp_test   ← 此刻还不存在，要等第 4 条
```

**失败怎么判断**：

| 报错 | 含义 |
|---|---|
| `CMake Error at CMakeLists.txt:N` | 构建脚本本身写错了（语法/变量名），改 `CMakeLists.txt` |
| `No CMAKE_CXX_COMPILER could be found` | 没装 g++：`sudo apt install -y g++` |
| `Could not find a package configuration file ... Threads` | 极少见，通常是工具链缺失，`sudo apt install -y build-essential` |
| `CMake 3.10 or higher is required` | 版本太老，`sudo apt install -y cmake` |

**一个要避免的坏习惯**：直接 `cmake .`（在源码目录里构建）。它会把 `CMakeCache.txt`、`Makefile`、`CMakeFiles/` 全拉进源码根目录，之后很难清理，`git status` 也会脏。`-S . -B build` 就是从源头避免这件事。

**要不要每次改代码都重跑？** 不用。只有**新增/删除源文件**或**改了 `CMakeLists.txt`** 时才需要重跑，改 `.cpp` 内容只需第 4 条。

---

## 第 4 条：`cmake --build build -j4`

**这条才是编译。** 它等价于 `cd build && make -j4`（CMake 只是帮你记住该调哪个构建工具）。

**内部发生的三件事**：

1. **编译**：每个 `.cpp` 单独编成一个 `.o`。共 5 个源文件，但 `main.cpp` 会被编 **两次**——因为 `httpd` 和 `httpd_p1` 是两个 target，编译宏不同（`POOL_THREADS=8` vs `=1`），必须各编一份。
2. **归档/链接**：把 `.o` 链成可执行文件。链了三次：`httpd`、`httpd_p1`、`tp_test`。
3. **`-j4`**：同时跑 4 个编译任务（这里按 CPU 核数给就行）。第一次全量编译大约几秒；之后改一个文件只会重编那一个，通常 <1 秒。

**期望输出（第一次构建）**：

```
[ 25%] Building CXX object CMakeFiles/httpd.dir/main.cpp.o
[ 25%] Building CXX object CMakeFiles/httpd.dir/http_server.cpp.o
...
[ 50%] Linking CXX executable httpd
[ 50%] Built target httpd
[ 50%] Building CXX object CMakeFiles/httpd_p1.dir/main.cpp.o
...
[100%] Built target httpd_p1
[100%] Built target tp_test
```

**怎么读**：

- `Building CXX object ...o` = 正在编译某个源文件；
- `Linking CXX executable xxx` = 正在链接成可执行文件；
- **`Built target xxx` 不等于"刚编译完"**，它的意思是"这个 target 已是最新状态"。所以第二次跑同一条命令，你只会看到三行 `Built target`，一个 `Building` 都没有 —— 这是**增量构建**在起作用，不是没生效。

**开了 `-Wall -Wextra` 却没有输出任何 `warning:`** —— 这也是一个结果：说明当前代码在这两个警告级别下是干净的。

**`httpd_p1` 存在的意义**（别当成冗余）：它是 `POOL_THREADS=1` 编出来的对照版本。README 里那张
`pool(8) 54 309 req/s` vs `pool(1) 60 403 req/s` 的表，就是拿这两个二进制在**同一台机器、同一条 wrk 命令**下跑出来的。
没有它，你就没法证明"瓶颈不在线程池"。

**失败怎么判断**：

| 现象 | 含义 |
|---|---|
| `error: 'xxx' was not declared` | 源码问题（或同步到了旧文件） |
| `undefined reference to 'pthread_create'` | 少了 `Threads::Threads` 链接（CMakeLists 已处理，出现说明 target 配错） |
| `No rule to make target 'build'` | 第 3 条没成功，`build/` 里没有 Makefile |
| `fatal error: socket_util.h: No such file` | 头文件目录没加进包含路径：检查 `CMakeLists.txt` 的 `HTTP_INCLUDE_DIRS`（T01b 分层后每个 target 都有 `target_include_directories`） |

---

## 第 5 条：`ls -l build/httpd build/httpd_p1 build/tp_test`

**动了什么**：只读取元信息，不执行这三个程序。

**它在验证**：三个 target 是不是都**成功链接**出来了。第 4 条输出被日志刷过去时，这条是最省事的确认方式。

**期望输出（三行，格式一致）**：

```
-rwxr-xr-x 1 dabing66 dabing66 1234567 Dec 14 23:20 build/httpd
-rwxr-xr-x 1 dabing66 dabing66 1234400 Dec 14 23:21 build/httpd_p1
-rwxr-xr-x 1 dabing66 dabing66  987654 Dec 14 23:22 build/tp_test
```

逐列看：

| 列 | 含义 | 在这里的意义 |
|---|---|---|
| `-rwxr-xr-x` | 类型 + 权限 | 首字符 `-` = 普通文件；含 `x` = 可执行（`ctest` 能直接跑它） |
| `1` | 硬链接数 | 无关 |
| `dabing66` (×2) | 所有者 / 所属组 | 无关 |
| `1234567` | 字节大小 | `httpd` 和 `httpd_p1` 大小接近（同一份源码，只差一个编译宏） |
| 时间 | 修改时间 | 应是你刚构建的时间；如果还是旧时间，说明没重新编译 |

想再确认一步可以加：

```bash
file build/httpd
# ELF 64-bit LSB pie executable, x86-64 ... dynamically linked
```

`ELF ... Linux` = 这是 **Linux 二进制，不是 Windows 的 `.exe`**。如果你在 Windows 目录里跑过 cmake，产出的会是 `.exe`，在这台 Ubuntu 上跑不起来 —— 这也是 T01 必须在 Ubuntu 侧执行的原因。

**失败怎么判断**：`ls: cannot access 'build/httpd_p1'` → 该 target 链接失败，往上翻第 4 条的输出找 `error:`（常见是 `main.cpp` 里用到了某个宏但没定义，或者重复定义）。

---

## 第 6 条：`ctest --test-dir build -V`

**这条是 T01 的验收点。** 它不编译任何东西，只做两件事：找到测试、执行测试、按**退出码**判定通过与否。

**它怎么找到测试的**：读 `build/CTestTestfile.cmake`（第 3 条由 `add_test()` 生成），里面写着"有个叫 `thread_pool` 的测试，命令是 `./tp_test`"。

**`-V` 的作用**：把测试程序自己打印的 `stdout` 透出来。不加 `-V` 你只会看到一行 `Passed`，看不到是哪 8 条断言过了。

**期望输出（完整）**：

```
UpdateCTestConfiguration  from :.../build/DartConfiguration.tcl
Test project /home/dabing66/projects/Http_epoll/build
    Start 1: thread_pool
1/1 Test #1: thread_pool .......................   Passed    0.83 sec

==== ThreadPool self-test ====          ← 以下都是 tp_test 自己的输出
[PASS] T1 future 返回正确结果
[PASS] T2 工作线程数 = N
[PASS] T3 线程复用（任务 500 个，线程不增长）
[PASS] T4 1000 个任务无丢失
[PASS] T5 future<void> 阻塞到任务完成
[PASS] T6 任务异常经 future 抛出
[PASS] T7 析构排空队列且不死锁
[PASS] T8 多生产者并发提交无竞态
[INFO] T9 threads=0: 已复现已知缺陷（任务永不执行，符合当前代码预期）
---- PASS=8  FAIL=0 ----

100% tests passed, 0 tests failed out of 1
```

**逐块读**：

| 输出 | 含义 |
|---|---|
| `Start 1: thread_pool` | ctest 启动了第 1 个测试，叫 `thread_pool` |
| `1/1 Test #1 ... Passed 0.83 sec` | 全部 1 个测试通过；0.83 秒大部分是 T3/T4 里 500~1000 个任务的调度时间 |
| `[PASS] T1 ... T8` | 8 条断言，每条对应线程池的一个语义承诺（见上表） |
| `[INFO] T9 ...` | **故意不是 PASS**：`ThreadPool(0)` 这个边界条件下任务永远不会执行，属于已知缺陷。写成 `INFO` 是为了"文档化"它，而不是掩盖 |
| `PASS=8  FAIL=0` | 测试程序自己的汇总。**这一行是 T01 的验收依据** |
| `100% tests passed` | ctest 层面的汇总，依据是 `tp_test` 的退出码（有 FAIL 时返回非 0） |

**这 8 条断言其实在保护什么**（改成面试话术就是"你的线程池保证什么"）：

- **T1/T5/T6**：`future` 通道正确 —— 返回值、`void`、异常三种情况都能穿过 `packaged_task` 回到提交方；
- **T2/T3**：线程数是**常量**，不是每任务一线程 —— 500 个任务线程数不涨，这是"池"的定义；
- **T4/T8**：任务不丢、多生产者并发提交无竞态 —— 队列与条件变量写对了；
- **T7**：析构能排空队列且不死锁 —— RAII 停机路径正确，这是最难写对的一处。

**失败怎么判断**：

| 现象 | 含义 |
|---|---|
| `[FAIL] T3 ... <- threads=9` | 每任务开了新线程，池没生效 |
| `[FAIL] T8` + `data race`（tsan 版） | 队列缺少锁保护 |
| 卡住不动（几秒都不返回） | 条件变量丢唤醒，或 `ThreadPool(0)` 死锁（T9 复现的就是这个） |
| `No tests were found` | cmake 版本 <3.20 不认 `--test-dir`，改 `cd build && ctest -V` |
| `Unable to find executable: tp_test` | 第 4 条没把 `tp_test` 链接出来 |

**一个必须知道的边界**：单测只测线程池这个**纯内存组件**，它不启动服务器、不 open socket、不读文件。
HTTP 层的正确性（路由、响应头、`Connection: close` 行为）由 `tests/integration_test.sh` 和两个压测脚本覆盖 —— 那是 T02 及以后的事。

---

## 这 6 条合起来，证明了三件事

1. **工程描述自洽**：`CMakeLists.txt` 能被一个第三方构建系统正确解析（第 3 条），别人 clone 下来也能编 —— 这是"可交付"的门槛；
2. **代码在目标平台上真能编过**：Linux + g++ + `-Wall -Wextra` 零告警、三个 target 全部链接成功（第 4、5 条）；
3. **核心组件行为符合承诺**：线程池 8 条语义断言全过（第 6 条）。

所以 README 里那些压测数字（6 万 req/s、pool(8) vs pool(1)）才有立足点：**它们是在一个可复现构建、单测通过的版本上测出来的**，不是"我这台机器上碰巧跑起来了"。

---

## 之后每次改代码的循环（就 2~3 条）

```bash
# 1. Windows 侧同步（改完代码必做）
#    PowerShell: powershell -ExecutionPolicy Bypass -File .\sync_to_ubuntu.ps1

# 2. Ubuntu 侧增量编译（通常 <1 秒）
cmake --build build -j4

# 3. 跑单测（改了线程池相关才必须，改 HTTP 层可以跳过）
ctest --test-dir build -V
```

只有**新增源文件**或**改了 `CMakeLists.txt`** 时，才需要重新执行一次第 3 条 `cmake -S . -B build ...`。

---

## 速查表

| 命令 | 阶段 | 产物 | 一句话 |
|---|---|---|---|
| `cd ~/projects/Http_epoll` | — | — | 进对目录，后面 `.` 才有意义 |
| `ls CMakeLists.txt` | 检查 | — | 同步到了吗 |
| `cmake -S . -B build -DCMAKE_BUILD_TYPE=Release` | 配置 | `build/Makefile`、`CMakeCache.txt`、`CTestTestfile.cmake` | **不编译**，只生成构建文件 + 检查依赖 |
| `cmake --build build -j4` | 编译+链接 | `build/httpd`、`httpd_p1`、`tp_test` | 真正的编译，4 路并行，增量 |
| `ls -l build/httpd build/httpd_p1 build/tp_test` | 检查 | — | 三个 ELF 都链接出来了 |
| `ctest --test-dir build -V` | 测试 | — | 跑 `tp_test`，看 `PASS=8 FAIL=0` |

**顺带记住两条**：`build/` 是纯生成物，已在 `.gitignore` 里，永远不要提交；要清理就 `rm -rf build`（下次 configure 会重建）。

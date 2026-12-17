# 编码与行尾规范化报告

> 日期：2026-12-16  ·  范围：`src/`、`tests/`、`docs/`、`README.md`、`TASKS.md`、`CMakeLists.txt`、`www/index.html`、`Http_epoll.slnx`
> 背景：Ubuntu 上执行 `bash tests/integration_test.sh` 报 `$'\r': 未找到命令`，根因是 Windows 编辑器写出的 CRLF 行尾；同时 GitHub 会按 UTF-8 渲染源码，GBK 注释会变乱码。本报告记录这次规范化的结果与验证。

## 一、结论

1. **`src/` + `tests/` 的 13 个文件**已于 2026-12-16 16:45 完成转码（GBK → UTF-8 无 BOM，CRLF → LF），本次逐字节复核**无损**。
2. 本次补齐了**剩余 7 个仍为 CRLF 的文本文件**（README/TASKS/CMakeLists/docs/www/slnx），只删除 CR 字节，内容零改动。
3. 当前全仓库 **23 个文本文件**统一为 **UTF-8（无 BOM）+ LF**，唯一例外是 `Http_epoll.vcxproj`（保留 BOM + CRLF，见第五节）。
4. 转码后源码仍 **零告警编译**，线程池单测 **PASS=8 FAIL=0**，行为未变。

## 二、变更清单

### 2.1 你已完成的部分（16:45，13 个文件）

| 文件 | 原编码 | 原行尾 | 字节（前 → 后） |
|---|---|---|---|
| `src/main.cpp` | GBK | CRLF | 4783 → 5415 |
| `src/core/thread_pool.h` | GBK | CRLF | 1787 → 1893 |
| `src/core/thread_pool.cpp` | GBK | CRLF | 1364 → 1536 |
| `src/http/http_server.h` | GBK | CRLF | 248 → 281 |
| `src/http/http_server.cpp` | GBK | CRLF | 4593 → 4985 |
| `src/http/http_util.h` | GBK | CRLF | 322 → 354 |
| `src/http/http_util.cpp` | GBK | CRLF | 694 → 717 |
| `src/net/socket_util.h` | ASCII | CRLF | 275 → 260 |
| `src/net/socket_util.cpp` | GBK | CRLF | 1187 → 1284 |
| `tests/integration_test.sh` | UTF-8 | CRLF | 6122 → 5954 |
| `tests/pool_http_test.sh` | UTF-8 | CRLF | 13482 → 13210 |
| `tests/wrk_pool_test.sh` | UTF-8 | CRLF | 14303 → 14043 |
| `tests/thread_pool_test.cpp` | UTF-8 | LF | 6235 → 6235（本就是 LF，内容未变） |

> 说明：GBK 中一个汉字 2 字节、UTF-8 中 3 字节，所以中文文件转码后体积变大；纯 ASCII 与已是 UTF-8 的文件只减少 CR 字节。

### 2.2 本次补齐的部分（7 个文件，仅删 CR）

| 文件 | 行尾 | 字节（前 → 后） | 校验 |
|---|---|---|---|
| `README.md` | CRLF → LF | 8852 → 8704 | 差 148 = CR 数 ✔ |
| `TASKS.md` | CRLF → LF | 16286 → 15975 | 差 311 = CR 数 ✔ |
| `CMakeLists.txt` | CRLF → LF | 2775 → 2706 | 差 69 = CR 数 ✔ |
| `docs/T01-walkthrough.md` | CRLF → LF | 16744 → 16418 | 差 326 = CR 数 ✔ |
| `docs/PLAN_30D.html` | CRLF → LF | 39690 → 39116 | 差 574 = CR 数 ✔ |
| `www/index.html` | CRLF → LF | 242 → 232 | 差 10 = CR 数 ✔ |
| `Http_epoll.slnx` | CRLF → LF | 344 → 332 | 差 12 = CR 数 ✔ |

## 三、无损性证据（四项独立校验）

| # | 校验 | 方法 | 结果 |
|---|---|---|---|
| 1 | 行数不丢 | 统计 LF 字节数，与转码前的内容行数比对 | 13/13 一致（`integration_test.sh` 168 行、`wrk_pool_test.sh` 260 行…） |
| 2 | 中文不丢字 | 用 12 条原文中文句子做逐字匹配（如 `用循环把 accept 队列一次清空`、`挡住 /../../etc/passwd 这类路径穿越`） | 12/12 命中 |
| 3 | 无替换字符/乱码 | 全量扫描 U+FFFD 与典型乱码签名（`锛 鈥 銆 鍣 闂 …`） | 0 处 |
| 4 | 字节恒等式 | GBK 文件：`新 = 旧 - CR + 非 ASCII 字符数`；UTF-8 文件：`新 = 旧 - CR` | 13/13 成立 |

> 第 4 项是最硬的证据：它把"每处变化"都归因到"CR 被删除"或"每个汉字 +1 字节"，没有第三个来源，即不存在内容替换。

## 四、编译与行为验证

| 检查 | 命令 | 结果 |
|---|---|---|
| 源码语法/告警 | `g++ -std=c++14 -fsyntax-only -Wall -Wextra` × 5 个源文件（POSIX 桩头） | **5/5 exit=0，0 诊断** |
| CMake 配置 | `cmake -S . -B <tmp> -G "MinGW Makefiles"` | 通过 |
| 线程池单测 | `cmake --build <tmp> --target tp_test` 并运行 | **PASS=8 FAIL=0**，T9 仍如实报已知缺陷 |
| shell 语法 | `bash -n tests/*.sh` | **本机无法执行**：Git Bash 在受限沙箱下无法创建信号管道；须在 Ubuntu 执行（见 6.1） |

## 五、保留项与理由

| 文件 | 策略 | 理由 |
|---|---|---|
| `Http_epoll.vcxproj` | 保留 UTF-8 **BOM** + CRLF | MSBuild / VS 工程的既有约定；改动会引入无意义的 XML 差异，且 VS 保存时会自动写回 |
| `.workbuddy/` | 不参与规范化 | 本地协作记忆，已被 `.gitignore` 排除，不入库 |

## 六、剩余动作

### 6.1 Ubuntu 侧（把 T01b 收口，同时验证 shell 语法）

```bash
cd ~/projects/Http_epoll
bash -n tests/integration_test.sh && bash -n tests/pool_http_test.sh && bash -n tests/wrk_pool_test.sh
file tests/*.sh src/main.cpp        # 不应再出现 "CRLF line terminators"；源码应为 UTF-8
rm -rf build && cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build -j4
ctest --test-dir build -V
pkill -f httpd; ./build/httpd & sleep 0.5; curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8080/
bash tests/integration_test.sh
```

> 注意：本次改动只发生在 Windows 工作区，**VM 上还是旧字节**，须重新同步（`sync_to_ubuntu.ps1`）或改用 git 拉取。

### 6.2 防止回潮（进 git 之前）

新建 `.gitattributes`，把"LF"从一次性的操作变成仓库级约束：

```gitattributes
* text=auto
*.sh   text eol=lf
*.cpp  text eol=lf
*.h    text eol=lf
*.md   text eol=lf
*.ps1     text eol=crlf
*.vcxproj text eol=crlf
*.slnx    text eol=crlf
*.bin binary
*.tgz binary
*.out binary
```

### 6.3 提交前抽查（30 秒）

```powershell
git add -A
git ls-files --eol | Select-String '\.sh$'      # 期望 i/lf w/lf
git ls-files | Select-String '^(obj|bin|build)/' # 期望无输出
```

### 6.4 GitHub 端验证

推送后打开仓库首页，确认 `README.md` 与 `src/*.cpp` 的中文注释**显示正常**——这一步是整条编码链的端到端验收。

## 七、复现本次检查

```powershell
# 编码 + 行尾 + BOM 全量审计
$u = New-Object System.Text.UTF8Encoding($false,$true)
Get-ChildItem src,tests,docs -Recurse -File -Include *.cpp,*.h,*.sh,*.md |
  ForEach-Object {
    $b = [System.IO.File]::ReadAllBytes($_.FullName)
    $cr = 0; foreach ($x in $b) { if ($x -eq 13) { $cr++ } }
    $enc = 'UTF-8'; try { [void]$u.GetString($b) } catch { $enc = 'NOT-UTF8' }
    '{0,-36} {1,-9} CR={2}' -f $_.Name, $enc, $cr
  }
```

#!/usr/bin/env bash
# ================================================================
# 线程池 x HTTP 服务器 联动测试
#
# 目的：验证 main.cpp 里的 ThreadPool pool(8) 是否真的在给 HTTP 服务干活。
#       测的不是"能不能返回 200"，而是"8 个 worker 是否同时在并发处理"。
#
# 目录：同步到 Ubuntu 后，在  ~/projects/Http_epoll  下执行
# 用法：bash tests/pool_http_test.sh
#
# 行为说明：
#   * 8080 端口没人监听 -> 自己编译/启动一个服务器，测完关掉它；
#   * 8080 已有服务（比如 VS 按 F5 起的）-> 附着到它上面测，不杀它。
# ================================================================
set -u

cd "$(dirname "$0")/.." || { echo "找不到项目根目录"; exit 1; }

# 源码分层后的编译参数（新增模块时改这两行）
SRC="src/main.cpp src/http/http_server.cpp src/http/http_util.cpp src/net/socket_util.cpp src/core/thread_pool.cpp"
INC="-Isrc/core -Isrc/net -Isrc/http"
ROOT_HTML="www/index.html"

HOST=127.0.0.1
PORT=8080
LOG=/tmp/pool_http_server.log
TMPD=$(mktemp -d)
SRV_PID=""
OWNED=0
PASS=0
FAIL=0
HLDPIDS=""

ok()   { echo "[PASS] $1"; PASS=$((PASS + 1)); }
bad()  { echo "[FAIL] $1"; [ $# -gt 1 ] && echo "         原因：$2"; FAIL=$((FAIL + 1)); }
note() { echo "[INFO] $1"; }
warn() { echo "[WARN] $1"; }

cleanup() {
    for p in $HLDPIDS; do kill "$p" 2>/dev/null; done
    if [ "$OWNED" = "1" ] && [ -n "$SRV_PID" ] && kill -0 "$SRV_PID" 2>/dev/null; then
        kill -INT "$SRV_PID" 2>/dev/null
        sleep 0.5
        # 本项目 epoll_wait(-1) 没有退出路径，SIGINT 大概率不起作用，这里兜底
        kill -0 "$SRV_PID" 2>/dev/null && kill -9 "$SRV_PID" 2>/dev/null
        wait "$SRV_PID" 2>/dev/null
    fi
    rm -rf "$TMPD"
}
trap cleanup EXIT

port_open() { (exec 3<>/dev/tcp/$HOST/$PORT) >/dev/null 2>&1; }

threads_of() { [ -d "/proc/$1/task" ] && ls "/proc/$1/task" | wc -l || echo 0; }
fds_of()     { [ -d "/proc/$1/fd" ]   && ls "/proc/$1/fd"   | wc -l || echo 0; }

echo "================================================"
echo " 线程池 x HTTP 服务器 联动测试"
echo "================================================"

# ---------------------------------------------------------------
echo
echo "--- 阶段 A：环境与进程 ---"
# ---------------------------------------------------------------
command -v g++  >/dev/null 2>&1 || { echo "缺少 g++，请执行： sudo apt install -y build-essential"; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "缺少 curl，请执行： sudo apt install -y curl"; exit 1; }

[ -f "$ROOT_HTML" ] && ok "A1 $ROOT_HTML 存在（服务器根目录 = www/）" \
                    || bad "A1 $ROOT_HTML 存在" "没有它所有请求都会 404，测试无意义"

# 选压测工具：优先 wrk（并发模型更接近真实），退而求其次 ab
BENCH=""
if command -v wrk >/dev/null 2>&1; then
    BENCH=wrk
elif command -v ab >/dev/null 2>&1; then
    BENCH=ab
fi
if [ -n "$BENCH" ]; then
    note "A2 压测工具：$BENCH"
else
    warn "A2 没有 wrk / ab，压力阶段会跳过。安装（二选一）："
    warn "    sudo apt install -y apache2-utils     # 提供 ab"
    warn "    sudo apt install -y wrk               # 提供 wrk（若源里没有见 README）"
fi

if port_open; then
    note "A3 端口 $PORT 已在监听 —— 附着到现有进程（不会被脚本杀掉）"
    SRV_PID=$(pgrep -f 'Http_epoll\.out' 2>/dev/null | head -1)
    [ -z "$SRV_PID" ] && SRV_PID=$(pgrep -f 'pool_bin' 2>/dev/null | head -1)
    [ -z "$SRV_PID" ] && warn "A3 找不到对应进程号，线程数/fd 观测会跳过"
else
    note "A3 端口 $PORT 空闲，准备自己起一个"
    BIN=""
    for p in ./Http_epoll.out ./bin/x64/Debug/Http_epoll.out; do
        [ -f "$p" ] && [ -x "$p" ] && { BIN="$p"; break; }
    done
    if [ -z "$BIN" ]; then
        note "A3 就地编译一份到 /tmp/pool_bin"
        if g++ -std=c++14 -pthread -o /tmp/pool_bin \
               $INC $SRC \
               >"$TMPD/build.log" 2>&1; then
            BIN=/tmp/pool_bin
        else
            bad "A3 得到可执行文件" "编译失败，日志：$TMPD/build.log"
            echo "---- PASS=$PASS FAIL=$FAIL ----"
            exit 1
        fi
    fi
    note "A3 使用可执行文件：$BIN"
    "$BIN" >"$LOG" 2>&1 &
    SRV_PID=$!
    OWNED=1
    for _ in $(seq 1 30); do port_open && break; sleep 0.2; done
    port_open || { bad "A3 服务器启动" "端口没起来，日志：$LOG"; cat "$LOG"; exit 1; }
    ok "A3 服务器已启动（pid=$SRV_PID，日志 $LOG）"
fi

# ---------------------------------------------------------------
echo
echo "--- 阶段 B：单请求基线（先确认服务器本身是对的）---"
# ---------------------------------------------------------------
CODE=$(curl -s --max-time 5 -o "$TMPD/body" -w "%{http_code}" "http://$HOST:$PORT/")
[ "$CODE" = "200" ] && ok "B1 GET / 返回 200" \
                    || bad "B1 GET / 返回 200" "实际 $CODE（000 = 连接被提前关闭）"

if [ -f "$TMPD/body" ] && cmp -s "$TMPD/body" "$ROOT_HTML"; then
    ok "B2 响应体与 index.html 逐字节一致"
else
    bad "B2 响应体与 index.html 逐字节一致" \
        "实际 $(wc -c < "$TMPD/body" 2>/dev/null || echo 0) 字节 / 期望 $(wc -c < "$ROOT_HTML") 字节"
fi

if [ -n "$SRV_PID" ]; then
    TH0=$(threads_of "$SRV_PID")
    [ "$TH0" -ge 9 ] && ok "B3 线程数 = $TH0（1 主线程 + 8 worker）" \
                     || bad "B3 线程数 >= 9" "实际 $TH0，主循环或线程池可能没起来"
    note "B3 当前 fd 数：$(fds_of "$SRV_PID")"
else
    note "B3 跳过线程数检查（不知道进程号）"
fi

echo
echo "--- 阶段 C：核心 —— 8 个 worker 是否同时在干活 ---"
# ---------------------------------------------------------------
# 手法：开 10 条连接，每条约只发半截请求头（没有结尾的 \r\n\r\n）。
#       服务器 EPOLLIN 一触发就把 fd 丢进线程池，worker 会阻塞在 recv 里
#       等剩下的字节，最多等到 SO_RCVTIMEO=2 秒。
#       于是 8 个 worker 全被占住 —— 此时第 11 个请求必须排队。
#   * 空转 / 线程池没生效  -> 第 11 个请求几乎立刻返回（< 0.5s）
#   * 正好 8 个 worker      -> 第 11 个请求约 1~2 秒（等某个 worker 超时释放）
#   * 只有 1 个 worker      -> 第 11 个请求要等 10 个任务排完，十几秒
echo "正在占满 worker（10 条半截请求）..."
for _ in $(seq 1 10); do
    (
        exec 3<>/dev/tcp/$HOST/$PORT || exit 1
        printf 'GET / HTTP/1.1\r\nHost: hold\r\n' >&3
        # 用 bash 内建 read 阻塞住连接（不起子进程，kill 掉本 subshell 就真释放）
        read -r -t 6 -u 3 _ || true
    ) &
    HLDPIDS="$HLDPIDS $!"
done
sleep 0.5

BUSY=$(curl -s --max-time 12 -o /dev/null -w '%{time_total}' "http://$HOST:$PORT/")
BUSY=${BUSY:-12}
note "worker 被占满时，第 11 个请求耗时：${BUSY}s"

for p in $HLDPIDS; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
HLDPIDS=""
sleep 2.5   # 等 worker 的 2 秒接收超时把残留连接清干净

IDLE=$(curl -s --max-time 5 -o /dev/null -w '%{time_total}' "http://$HOST:$PORT/")
IDLE=${IDLE:-5}
note "worker 空闲时，同一请求耗时：${IDLE}s"

if awk -v v="$BUSY" 'BEGIN{exit !(v > 0.8 && v < 3.5)}'; then
    ok "C1 并发度符合 pool(8)：占满时被阻塞约 2 秒，说明 8 个 worker 并行工作"
elif awk -v v="$BUSY" 'BEGIN{exit !(v <= 0.8)}'; then
    bad "C1 并发度符合 pool(8)" "占满后请求仍是 ${BUSY}s —— worker 没被真正占用，线程池可能没接上请求处理"
else
    bad "C1 并发度符合 pool(8)" "占满后耗时 ${BUSY}s 偏长 —— worker 数量可能少于 8，或任务在队列里堆积"
fi

if awk -v v="$IDLE" 'BEGIN{exit !(v < 0.5)}'; then
    ok "C2 压力撤掉后恢复空闲（${IDLE}s）"
else
    bad "C2 压力撤掉后恢复空闲" "空闲时仍要 ${IDLE}s，worker 可能被卡住/泄漏"
fi

# ---------------------------------------------------------------
echo
echo "--- 阶段 D：压力测试 + 资源回落 ---"
# ---------------------------------------------------------------
FD1=$(fds_of "$SRV_PID"); TH1=$(threads_of "$SRV_PID")

if [ "$BENCH" = "wrk" ]; then
    note "D1 轻压：wrk -t2 -c8 -d5s （8 并发 = 恰好喂满 8 个 worker）"
    OUT=$(wrk -t2 -c8 -d5s --latency "http://$HOST:$PORT/" 2>&1)
    printf '%s\n' "$OUT" | grep -E 'Thread Stats|Latency|Req/Sec|Socket errors|Non-2xx|Requests/sec' | sed 's/^/        /'
    N20=$(printf '%s\n' "$OUT" | awk '/Non-2xx/{print $NF+0}'); N20=${N20:-0}
    SOCKERR=$(printf '%s\n' "$OUT" | awk '/Socket errors/{gsub(/[^0-9 ]/,"",$0); n=0; for(i=1;i<=NF;i++)n+=$i; print n+0}')
    SOCKERR=${SOCKERR:-0}
    RPS=$(printf '%s\n' "$OUT" | awk '/Requests\/sec/{print $2+0}'); RPS=${RPS:-0}
    [ "$N20" = "0" ] && ok "D2 无非 2xx 响应" || bad "D2 无非 2xx 响应" "Non-2xx = $N20，业务逻辑有问题"
    [ "$SOCKERR" = "0" ] && ok "D3 无 socket 错误" || bad "D3 无 socket 错误" "socket errors = $SOCKERR"
    note "D3 吞吐：${RPS} req/s"

    note "D4 重压：wrk -t4 -c50 -d10s （明显超过 pool(8) 的容量）"
    OUT2=$(wrk -t4 -c50 -d10s --latency "http://$HOST:$PORT/" 2>&1)
    printf '%s\n' "$OUT2" | grep -E 'Latency|Socket errors|Non-2xx|Requests/sec' | sed 's/^/        /'
elif [ "$BENCH" = "ab" ]; then
    note "D1 轻压：ab -n 3000 -c8 （8 并发 = 恰好喂满 8 个 worker）"
    OUT=$(ab -n 3000 -c8 "http://$HOST:$PORT/" 2>&1)
    printf '%s\n' "$OUT" | grep -E 'Complete requests|Failed requests|Non-2xx|Requests per second|Time per request|Transfer rate' | sed 's/^/        /'
    FAILED=$(printf '%s\n' "$OUT" | awk -F: '/^Failed requests/{gsub(/ /,"",$2); print $2+0}'); FAILED=${FAILED:-1}
    N20=$(printf '%s\n' "$OUT" | awk -F: '/^Non-2xx/{gsub(/ /,"",$2); print $2+0}'); N20=${N20:-1}
    RPS=$(printf '%s\n' "$OUT" | awk -F: '/^Requests per second/{print $2+0}'); RPS=${RPS:-0}
    [ "$FAILED" = "0" ] && ok "D2 无失败请求" || bad "D2 无失败请求" "Failed requests = $FAILED"
    [ "$N20" = "0" ] && ok "D3 无非 2xx 响应" || bad "D3 无非 2xx 响应" "Non-2xx = $N20"
    note "D3 吞吐：${RPS} req/s"

    note "D4 重压：ab -n 5000 -c50 （明显超过 pool(8) 的容量）"
    OUT2=$(ab -n 5000 -c50 "http://$HOST:$PORT/" 2>&1)
    printf '%s\n' "$OUT2" | grep -E 'Complete requests|Failed requests|Non-2xx|Requests per second|Time per request' | sed 's/^/        /'
else
    note "D1/D4 跳过（没有压测工具）"
fi

note "D4 额外说明：receive/connect 类错误在 c50 下可能出现，先看是不是这两类："
note "     connect 错误 -> backlog（当前 512）或 ulimit -n 到顶，属于容量上限，不是线程池 bug"
note "     read/write 错误 -> 服务器提前关闭了连接，才是要修的 bug"

if [ -n "$SRV_PID" ]; then
    # 逐线程 CPU：如果 8 个 worker 都分摊到 CPU，就是"池在并行干活"的直接证据
    if [ -d "/proc/$SRV_PID/task" ]; then
        echo "        线程 CPU 明细（累计秒数，load 时 worker 应该都有非零值）："
        for t in /proc/$SRV_PID/task/*; do
            tid=$(basename "$t")
            ut=$(awk '/^utime/{print $2}' "$t/stat" 2>/dev/null); ut=${ut:-0}
            st=$(awk '/^stime/{print $2}' "$t/stat" 2>/dev/null); st=${st:-0}
            sec=$(awk -v u="$ut" -v s="$st" 'BEGIN{printf "%.2f", (u+s)/100}')
            echo "            tid=$tid  cpu=${sec}s"
        done
    fi

    FD2=$(fds_of "$SRV_PID"); TH2=$(threads_of "$SRV_PID")
    [ $((FD2 - FD1)) -le 5 ] && ok "D5 fd 数回落（${FD1} -> ${FD2}，无泄漏）" \
                             || bad "D5 fd 数回落" "${FD1} -> ${FD2}，疑似 fd 泄漏"
    [ "$TH2" -eq "$TH1" ] && ok "D6 线程数稳定（${TH1} -> ${TH2}，线程复用，不是每请求开线程）" \
                          || bad "D6 线程数稳定" "${TH1} -> ${TH2}"

    CODE=$(curl -s --max-time 5 -o /dev/null -w "%{http_code}" "http://$HOST:$PORT/")
    [ "$CODE" = "200" ] && ok "D7 压测后服务器仍健康（200）" || bad "D7 压测后服务器仍健康" "实际 $CODE"
fi

# ---------------------------------------------------------------
echo
echo "--- 阶段 E：结论 ---"
# ---------------------------------------------------------------
echo "---- PASS=$PASS FAIL=$FAIL ----"
if [ "$FAIL" -eq 0 ]; then
    echo "结论：线程池在 HTTP 服务器上工作正常：8 个 worker 并行处理、任务无丢失、"
    echo "      压力后 fd 与线程数都能回落。"
else
    echo "结论：有 $FAIL 项不符合预期，按上面的 [FAIL] 行定位："
    echo "      C1 异常       -> 线程池并发度/接入逻辑问题（main.cpp 的 enqueue 分支）"
    echo "      D2/D3 异常    -> 是 HTTP 处理逻辑问题，不是线程池问题（看 http_server.cpp）"
    echo "      D5 异常       -> fd 泄漏：worker 没 close，或主线程也在 close"
    echo "      D6 异常       -> 线程数增长：脱离了线程池（每请求 std::thread）"
fi
note "服务器日志：$LOG"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1

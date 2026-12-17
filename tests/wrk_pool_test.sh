#!/usr/bin/env bash
# ================================================================
# wrk 版线程池测试：阶梯并发扫描 + pool(8) / pool(1) 对照实验
#
# 它要回答的问题只有一个：
#   "main.cpp 里的 ThreadPool pool(8) 到底有没有在扛 HTTP 并发？"
#
# 手法：
#   1) 并发从 1 阶梯加到 64，看吞吐在哪一级"上不去了"。若卡点正好在 8
#      附近 -> 8 个 worker 全被喂满，池是瓶颈也是主力，说明池确实在干活。
#   2) 同一台机器再编一个 -DPOOL_THREADS=1 的版本，用同一个 wrk 命令打，
#      吞吐倍数≈8 才真正证明"并发能力来自池大小"，而不是来自别的东西。
#
# 用法（Ubuntu，项目根目录）：bash tests/wrk_pool_test.sh [每级时长秒数,默认5]
# 依赖：wrk（sudo apt install -y wrk；源里没有就按下面 README 从源码编）
# ================================================================
set -u

cd "$(dirname "$0")/.." || { echo "找不到项目根目录"; exit 1; }

# 源码分层后的编译参数（新增模块时改这两行）
SRC="src/main.cpp src/http/http_server.cpp src/http/http_util.cpp src/net/socket_util.cpp src/core/thread_pool.cpp"
INC="-Isrc/core -Isrc/net -Isrc/http"
ROOT_HTML="www/index.html"

HOST=127.0.0.1
PORT=8080
DUR=${1:-5}
TMPD=$(mktemp -d)
SRV_PID=""
LOG=/tmp/wrk_pool_server.log
BIGFILE=pool_big.bin          # 文件名；实际文件放在网站根目录 www/ 下
BIGFILE_PATH="www/$BIGFILE"

ok()   { echo "[PASS] $1"; }
bad()  { echo "[FAIL] $1"; }
note() { echo "[INFO] $1"; }
warn() { echo "[WARN] $1"; }

cleanup() {
    # 本项目 epoll_wait(-1) 没有退出路径，SIGINT 无效，只能 -9
    if [ -n "$SRV_PID" ] && kill -0 "$SRV_PID" 2>/dev/null; then
        kill -9 "$SRV_PID" 2>/dev/null
        wait "$SRV_PID" 2>/dev/null
    fi
    rm -f "$BIGFILE_PATH"
    rm -rf "$TMPD"
}
trap cleanup EXIT

port_open()  { (exec 3<>/dev/tcp/$HOST/$PORT) >/dev/null 2>&1; }
threads_of() { [ -d "/proc/$1/task" ] && ls "/proc/$1/task" | wc -l || echo 0; }
fds_of()     { [ -d "/proc/$1/fd" ]   && ls "/proc/$1/fd"   | wc -l || echo 0; }

# ---------------- 前置检查 ----------------
echo "================================================================"
echo " wrk 版线程池测试    每级时长 ${DUR}s    目标 http://$HOST:$PORT/"
echo "================================================================"

command -v wrk >/dev/null 2>&1 || {
    echo "缺少 wrk。二选一："
    echo "  A) sudo apt install -y wrk"
    echo "  B) 从源码编译（源里没有时）："
    echo "     sudo apt install -y build-essential libssl-dev git"
    echo "     git clone https://github.com/wg/wrk && cd wrk && make -j && sudo cp wrk /usr/local/bin/"
    exit 1
}
command -v g++ >/dev/null 2>&1 || { echo "缺少 g++： sudo apt install -y build-essential"; exit 1; }
[ -f "$ROOT_HTML" ] || { echo "没有 $ROOT_HTML，请求会全 404，测试无意义"; exit 1; }

if port_open; then
    echo "端口 $PORT 已被占用。本脚本需要自己控制 worker 数，请先关掉现有服务："
    echo "  kill -9 \$(pgrep -f httpd)     # 或在 VS 里停止调试"
    exit 1
fi

# 并发收益要靠多核才体现得出来：单核 VM 上 8 个 worker 只是轮流跑，看倍数没意义
CORES=$(nproc 2>/dev/null || echo 1)
note "本机 CPU 核数：$CORES"
if [ "$CORES" -lt 2 ]; then
    warn "只有 $CORES 核：阶段 2 的吞吐倍数会接近 1，那是 CPU 限制，不是线程池的问题。"
    warn "证明\"池真的在并发\"请改用测试手法：bash tests/pool_http_test.sh（占满法，不依赖多核）"
fi
# 本服务器每条响应都带 Connection: close，所以 wrk 每发一个请求都要重新建 TCP 连接。
# 这意味着测出来的是"短连接 QPS"，主线程的 accept 也会参与成为瓶颈之一，属正常现象。
note "本服务器每响应完就关连接（Connection: close），wrk 会自动重连；测的是短连接 QPS"

# ---------------- 编译两个版本 ----------------
note "编译 pool(8) 与 pool(1) 两个可执行文件（唯一差别是 -DPOOL_THREADS）"
g++ -std=c++14 -pthread -O2 -DPOOL_THREADS=8 -o "$TMPD/httpd_p8" $INC $SRC >"$TMPD/b8.log" 2>&1 || { bad "编译 pool(8)"; cat "$TMPD/b8.log"; exit 1; }
g++ -std=c++14 -pthread -O2 -DPOOL_THREADS=1 -o "$TMPD/httpd_p1" $INC $SRC >"$TMPD/b1.log" 2>&1 || { bad "编译 pool(1)"; cat "$TMPD/b1.log"; exit 1; }
ok "两个版本都编译成功"

start_srv() { # $1 = 可执行文件
    "$1" >"$LOG" 2>&1 &
    SRV_PID=$!
    for _ in $(seq 1 25); do port_open && return 0; sleep 0.2; done
    return 1
}
stop_srv() {
    [ -n "$SRV_PID" ] && kill -9 "$SRV_PID" 2>/dev/null
    wait "$SRV_PID" 2>/dev/null
    SRV_PID=""
    for _ in $(seq 1 20); do port_open || return 0; sleep 0.1; done
}

# ---------------- 单次 wrk 测量 ----------------
# 结果写进全局：RPS AVG P99 N2 SCON SREAD SWRITE STO
measure() { # $1 = 连接数, $2 = 请求路径（默认 /）
    local c=$1 path=${2:-/} t=2 out
    # wrk 要求 连接数 >= 线程数，c=1 时必须单线程
    [ "$c" -lt 2 ] && t=1
    out=$(wrk -t"$t" -c"$c" -d"${DUR}s" --timeout 5s --latency "http://$HOST:$PORT$path" 2>&1)
    RPS=$(printf '%s\n' "$out"   | awk '/^Requests\/sec:/{print $2+0}')
    AVG=$(printf '%s\n' "$out"   | awk '/^[[:space:]]+Latency/{print $2; exit}')
    P99=$(printf '%s\n' "$out"   | awk '$1=="99%"{print $2; exit}')
    N2=$(printf '%s\n'  "$out"   | awk '/Non-2xx/{print $NF+0}')
    SCON=$(printf '%s\n' "$out"  | awk '/Socket errors/{split($0,a,","); for(i in a) if(a[i]~/connect/){gsub(/[^0-9]/,"",a[i]); print a[i]+0; exit}}')
    SREAD=$(printf '%s\n' "$out" | awk '/Socket errors/{split($0,a,","); for(i in a) if(a[i]~/read/){gsub(/[^0-9]/,"",a[i]); print a[i]+0; exit}}')
    SWRITE=$(printf '%s\n' "$out"| awk '/Socket errors/{split($0,a,","); for(i in a) if(a[i]~/write/){gsub(/[^0-9]/,"",a[i]); print a[i]+0; exit}}')
    STO=$(printf '%s\n'  "$out"  | awk '/Socket errors/{split($0,a,","); for(i in a) if(a[i]~/timeout/){gsub(/[^0-9]/,"",a[i]); print a[i]+0; exit}}')
    RPS=${RPS:-0}; AVG=${AVG:-"-"}; P99=${P99:-"-"}; N2=${N2:-0}
    SCON=${SCON:-0}; SREAD=${SREAD:-0}; SWRITE=${SWRITE:-0}; STO=${STO:-0}
}

# ---------------- 阶段 1：pool(8) 阶梯扫描 ----------------
echo
echo "--- 阶段 1：pool(8) 阶梯并发扫描 ---"
echo "    （wrk -c<N> -d${DUR}s，t=2（c=1 时 t=1）；8 并发 = 恰好每个 worker 一条连接）"
start_srv "$TMPD/httpd_p8" || { bad "启动 pool(8)"; cat "$LOG"; exit 1; }
ok "pool(8) 已启动（pid=$SRV_PID，线程数 $(threads_of "$SRV_PID")）"

printf '  %-5s %-12s %-9s %-9s %-6s %-14s\n' "并发" "吞吐(req/s)" "平均延迟" "P99延迟" "非2xx" "socket错误(c/r/w/t)"
RPS8=""; AVG8="-"; P998="-"; RPS_PREV=""; PLATEAU_AT=""
for c in 1 2 4 8 16 32 64; do
    measure "$c"
    printf '  %-5s %-12s %-9s %-9s %-6s %s/%s/%s/%s\n' \
        "$c" "$RPS" "$AVG" "$P99" "$N2" "$SCON" "$SREAD" "$SWRITE" "$STO"
    if [ "$c" = "8" ]; then RPS8=$RPS; AVG8=$AVG; P998=$P99; fi
    # 记录吞吐首次"涨不动"的并发点（增幅 < 15%）。注意 RPS 可能带小数，不能用 test 的 -gt 比较
    if [ -z "$PLATEAU_AT" ] && [ -n "$RPS_PREV" ]; then
        if awk -v a="$RPS" -v b="$RPS_PREV" 'BEGIN{exit !(b > 0 && a < b * 1.15)}'; then
            PLATEAU_AT=$c
        fi
    fi
    RPS_PREV=$RPS
done
echo
if [ -n "$PLATEAU_AT" ] && [ "$PLATEAU_AT" -le 8 ]; then
    note "吞吐在 c=$PLATEAU_AT 附近就变平 —— 正好对上 pool(8) 的容量上限：池被喂满了"
elif [ -n "$PLATEAU_AT" ]; then
    note "吞吐到 c=$PLATEAU_AT 才变平 —— 8 个 worker 早就满了，说明更前面还有瓶颈（主线程 accept 串行 / backlog）"
else
    note "1~64 并发内吞吐一直线性上涨 —— 限制不在 worker 数，继续往上加并发才测得出来"
fi
note "注意：c=32/64 时若只有 connect 错误，是 backlog（当前 512）或 ulimit -n 到顶，"
note "      属于容量上限，不是线程池 bug；出现 read/write 错误才是要查的问题。"

# ---------------- 阶段 2：pool(8) vs pool(1) 对照 ----------------
echo
echo "--- 阶段 2：对照实验 —— pool(8) vs pool(1)，同样 c=8 ---"
stop_srv
start_srv "$TMPD/httpd_p1" || { bad "启动 pool(1)"; cat "$LOG"; exit 1; }
ok "pool(1) 已启动（pid=$SRV_PID，线程数 $(threads_of "$SRV_PID")）"
measure 8
RPS1=$RPS; AVG1=$AVG; P991=$P99; N21=$N2
printf '  %-16s %-12s %-9s %-9s\n' "版本" "吞吐(req/s)" "平均延迟" "P99延迟"
printf '  %-16s %-12s %-9s %-9s\n' "pool(8)" "$RPS8" "$AVG8" "$P998"
printf '  %-16s %-12s %-9s %-9s\n' "pool(1)" "$RPS1" "$AVG1" "$P991"
echo
RATIO=$(awk -v a="$RPS8" -v b="$RPS1" 'BEGIN{ if(b<=0) print 0; else printf "%.2f", a/b }')
note "吞吐倍数 pool(8) / pool(1) = ${RATIO}x，pool(1) 非2xx = ${N21}"
if [ "$CORES" -ge 4 ]; then NEED=2; else NEED=1.5; fi
if [ "$CORES" -lt 2 ]; then
    warn "单核环境跳过倍数判定；请以 pool_http_test.sh 的占满法结论为准"
elif awk -v r="$RATIO" -v n="$NEED" 'BEGIN{exit !(r >= n)}'; then
    ok "线程池规模确实决定并发能力（${RATIO}x >= ${NEED}x）—— 池在 HTTP 服务里正常工作"
elif awk -v r="$RATIO" 'BEGIN{exit !(r >= 0.8)}'; then
    warn "两版吞吐接近（${RATIO}x）：不是池坏了，而是这次负载压根没压到 worker 上"
    note "    短连接 + 内存里的小文件，瓶颈在主线程 accept/epoll_ctl（约 6 万 req/s 就顶住）"
    note "    往下看阶段 4：换成 1MB 大文件让 worker 真出力，才能区分 8 个 worker 和 1 个"
else
    bad "pool(8) 反而明显慢于 pool(1)（${RATIO}x），这才是异常"
    note "    可能原因：锁竞争 / 调度抖动 / 某个 worker 卡在慢客户端上"
fi

# ---------------- 阶段 3：长跑看线程与 fd 是否稳定 ----------------
echo
echo "--- 阶段 3：长跑 20s（c=8），看线程数与 fd 是否稳定 ---"
stop_srv
start_srv "$TMPD/httpd_p8" || { bad "启动 pool(8)"; cat "$LOG"; exit 1; }
TH_BASE=$(threads_of "$SRV_PID"); FD_BASE=$(fds_of "$SRV_PID")
MAXTH=$TH_BASE; MAXFD=$FD_BASE
wrk -t2 -c8 -d20s --timeout 5s "http://$HOST:$PORT/" >/dev/null 2>&1 &
WPID=$!
while kill -0 "$WPID" 2>/dev/null; do
    th=$(threads_of "$SRV_PID"); fd=$(fds_of "$SRV_PID")
    [ "$th" -gt "$MAXTH" ] && MAXTH=$th
    [ "$fd" -gt "$MAXFD" ] && MAXFD=$fd
    sleep 1
done
wait "$WPID" 2>/dev/null
sleep 1
FD_END=$(fds_of "$SRV_PID"); TH_END=$(threads_of "$SRV_PID")
echo "  起始：线程 $TH_BASE / fd $FD_BASE    峰值：线程 $MAXTH / fd $MAXFD    结束：线程 $TH_END / fd $FD_END"
[ "$MAXTH" -eq "$TH_BASE" ] && ok "长跑期间线程数恒为 $TH_BASE（线程复用，没有每请求开线程）" \
                            || bad "长跑期间线程数增长到 $MAXTH"
[ $((FD_END - FD_BASE)) -le 3 ] && ok "fd 回落到基线（无泄漏）" \
                               || bad "fd 未回落：$FD_BASE -> $FD_END，疑似 worker 漏 close"
CODE=$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' "http://$HOST:$PORT/")
[ "$CODE" = "200" ] && ok "长跑后服务器仍健康（200）" || bad "长跑后服务器异常（$CODE）"

# ---------------- 阶段 4：大文件重负载，让 worker 真出力 ----------------
# 小文件在内存里 20µs 就发完，请求成本主要落在"建连 + 主线程 accept"上，
# 于是 8 个 worker 和 1 个 worker 看起来一样快（阶段 2 会得到 ≈1.0x）。
# 换成 1MB 文件后，响应体要走 worker 里的 send_all 循环，worker 数量立刻拉开差距。
echo
echo "--- 阶段 4：重负载对照 —— 1MB 文件，pool(8) vs pool(1)，c=8 ---"
if head -c 1048576 /dev/zero > "$BIGFILE_PATH" 2>/dev/null; then
    ok "已生成测试文件 $BIGFILE_PATH（1MB，放在网站根目录 www/，测完自动删）"
    stop_srv
    start_srv "$TMPD/httpd_p8" || { bad "启动 pool(8)"; cat "$LOG"; exit 1; }
    measure 8 "/$BIGFILE"; RBIG8=$RPS; NBIG8=$N2

    if [ "$RBIG8" = "0" ]; then
        warn "1MB 文件请求全部失败（检查是否在项目根目录启动、www/ 是否可写），跳过阶段 4"
    else
        stop_srv
        start_srv "$TMPD/httpd_p1" || { bad "启动 pool(1)"; cat "$LOG"; exit 1; }
        measure 8 "/$BIGFILE"; RBIG1=$RPS; NBIG1=$N2
        printf '  %-16s %-14s %-10s\n' "版本" "吞吐(1MB/req)" "非2xx"
        printf '  %-16s %-14s %-10s\n' "pool(8)" "$RBIG8 req/s" "$NBIG8"
        printf '  %-16s %-14s %-10s\n' "pool(1)" "$RBIG1 req/s" "$NBIG1"
        BRATIO=$(awk -v a="$RBIG8" -v b="$RBIG1" 'BEGIN{ if(b<=0) print 0; else printf "%.2f", a/b }')
        note "重负载下吞吐倍数 pool(8) / pool(1) = ${BRATIO}x"
        if awk -v r="$BRATIO" 'BEGIN{exit !(r >= 2)}'; then
            ok "重负载下池的并发收益明确（${BRATIO}x）—— 8 个 worker 真的在并行发数据"
        elif awk -v r="$BRATIO" 'BEGIN{exit !(r >= 1.4)}'; then
            warn "重负载下只有 ${BRATIO}x：部分并行，loopback 带宽或 CPU 可能已到上限"
        else
            bad "重负载下仍无并发收益（${BRATIO}x），需要检查 worker 是否真在并行执行"
        fi
    fi
    rm -f "$BIGFILE_PATH"
else
    warn "生成 $BIGFILE_PATH 失败，跳过阶段 4"
fi

# ---------------- 判读 ----------------
echo
echo "--- 怎么下结论 ---"
cat <<'EOF'
  c=8 之后吞吐明显变平、延迟随并发上台阶            => 池已满负荷，容量上限可见
  阶段 4 重负载 pool(8)/pool(1) >= 2 倍              => 并发能力来自池大小，最硬的证据
  阶段 2 小负载倍数 ≈1.0x                            => 正常现象：瓶颈在主线程 accept，不在池
  c=8 出现 read/write 错误                           => 服务器提前关连接，是 bug
  c=32/64 只有 connect 错误                          => backlog（当前 512）或 ulimit -n 到顶
  线程数一直 9、fd 峰值后回落                        => 没有泄漏、没有绕开池开线程
EOF
note "服务器日志：$LOG"

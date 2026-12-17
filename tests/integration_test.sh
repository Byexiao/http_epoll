#!/usr/bin/env bash
# Http_epoll 集成测试（在 Ubuntu 的项目根目录执行）
# 用法：bash tests/integration_test.sh
# 只启动/停止本脚本自己拉起的服务器，不修改任何源码。
set -u

cd "$(dirname "$0")/.." || { echo "找不到项目根目录"; exit 1; }

# 源码分层后的编译参数（新增模块时改这两行）
SRC="src/main.cpp src/http/http_server.cpp src/http/http_util.cpp src/net/socket_util.cpp src/core/thread_pool.cpp"
INC="-Isrc/core -Isrc/net -Isrc/http"
ROOT_HTML="www/index.html"

HOST=127.0.0.1
PORT=8080
LOG=/tmp/http_epoll_server.log
TMPD=$(mktemp -d)
PID=""
PASS=0
FAIL=0

cleanup() {
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
        kill -INT "$PID" 2>/dev/null
        sleep 0.3
        kill -0 "$PID" 2>/dev/null && kill -9 "$PID" 2>/dev/null
        wait "$PID" 2>/dev/null
    fi
    rm -rf "$TMPD"
}
trap cleanup EXIT

ok()   { echo "[PASS] $1"; PASS=$((PASS + 1)); }
bad()  { echo "[FAIL] $1  <- $2"; FAIL=$((FAIL + 1)); }
note() { echo "[INFO] $1"; }

echo "==== Http_epoll 集成测试 ===="

echo
echo "--- 阶段 A：静态检查（不需要启动服务器）---"
command -v g++ >/dev/null 2>&1 || { echo "缺少 g++，请先安装 build-essential"; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "缺少 curl，请先 sudo apt install curl"; exit 1; }

if g++ -std=c++14 -pthread -Wall -Wextra -fsyntax-only \
       $INC $SRC \
       >"$TMPD/compile.log" 2>&1; then
    ok "A1 全部源文件通过编译检查"
else
    bad "A1 全部源文件通过编译检查" "编译报错，见 $TMPD/compile.log"
fi
WARN=$(grep -c "warning:" "$TMPD/compile.log" 2>/dev/null || true)
note "A2 编译警告 ${WARN} 条（include guard 分号、recv 返回值未检查等），警告不算失败"

echo
echo "--- 阶段 B：启动与监听 ---"
BIN=""
for p in ./build/httpd ./Http_epoll.out /tmp/http_epoll_test_bin; do
    [ -x "$p" ] && { BIN="$p"; break; }
done
if [ -z "$BIN" ]; then
    note "未找到可执行文件，尝试就地编译一个"
    if g++ -std=c++14 -pthread -o /tmp/http_epoll_test_bin \
           $INC $SRC \
           >"$TMPD/build.log" 2>&1; then
        BIN=/tmp/http_epoll_test_bin
    fi
fi
if [ -z "$BIN" ]; then
    bad "B0 得到可执行文件" "编译失败，查看 $TMPD/build.log"
    echo "---- PASS=$PASS FAIL=$FAIL ----"
    exit 1
fi
note "使用可执行文件：$BIN"

if (echo > /dev/tcp/$HOST/$PORT) >/dev/null 2>&1; then
    note "B0 端口 $PORT 已有服务在监听，脚本不启动新进程，直接测它"
else
    "$BIN" >"$LOG" 2>&1 &
    PID=$!
    for i in $(seq 1 25); do
        (echo > /dev/tcp/$HOST/$PORT) >/dev/null 2>&1 && break
        sleep 0.2
    done
fi

if (echo > /dev/tcp/$HOST/$PORT) >/dev/null 2>&1; then
    ok "B1 端口 $PORT 正在监听"
else
    bad "B1 端口 $PORT 正在监听" "服务器没起来，日志见 $LOG"
    echo "---- PASS=$PASS FAIL=$FAIL ----"
    exit 1
fi

if [ -n "$PID" ] && [ -d "/proc/$PID/task" ]; then
    TH=$(ls /proc/$PID/task | wc -l)
    [ "$TH" -ge 9 ] && ok "B2 线程数 >= 9（主线程 + 8 worker），实际 $TH" \
                    || bad "B2 线程数 >= 9" "实际 $TH"
fi

echo
echo "--- 阶段 C：单请求正确性 ---"
CODE=$(curl -s --max-time 3 -o "$TMPD/body" -w "%{http_code}" "http://$HOST:$PORT/")
[ "$CODE" = "200" ] && ok "C1 GET / 返回 200" \
                    || bad "C1 GET / 返回 200" "实际 $CODE（000 通常表示连接被提前关闭）"
if cmp -s "$TMPD/body" "$ROOT_HTML"; then
    ok "C2 响应体与 index.html 逐字节一致"
else
    bad "C2 响应体与 index.html 逐字节一致" \
        "实际 $(wc -c < "$TMPD/body") 字节 / 期望 $(wc -c < "$ROOT_HTML") 字节"
fi

# 404 的响应体按设计就是空的（Content-Length: 0），所以不能用 body 字节数判断完整性。
# 正确做法：状态码必须是 404、curl 正常结束（响应头没被截断）、body 为空。
C404=$(curl -s --max-time 3 -o "$TMPD/404" -w "%{http_code}" "http://$HOST:$PORT/no_such_file_12345")
RC404=$?
B404=$(wc -c < "$TMPD/404")
if [ "$C404" = "404" ] && [ "$RC404" -eq 0 ] && [ "$B404" -eq 0 ]; then
    ok "C3 404 状态码正确、响应未被截断（body 0 字节）"
else
    bad "C3 404 状态码正确、响应未被截断" "状态码=$C404 curl退出码=$RC404 body=$B404 字节"
fi

echo
echo "--- 阶段 D：并发与资源 ---"
FD0=0; TH0=0
[ -n "$PID" ] && [ -d "/proc/$PID/fd" ]   && FD0=$(ls /proc/$PID/fd | wc -l)
[ -n "$PID" ] && [ -d "/proc/$PID/task" ] && TH0=$(ls /proc/$PID/task | wc -l)

CPIDS=""
for i in $(seq 1 30); do
    (curl -s --max-time 3 -o /dev/null -w "%{http_code}" "http://$HOST:$PORT/" > "$TMPD/c$i") &
    CPIDS="$CPIDS $!"
done
for p in $CPIDS; do wait "$p" 2>/dev/null; done

OKN=0; ERRN=0
for f in "$TMPD"/c[0-9]*; do
    # curl -w 的输出没有结尾换行，read 在 EOF 会返回非 0，
    # 因此不能用 `read ... || c=000`（会把成功的 200 覆盖成 000，全部误判失败）。
    c=$(tr -d '\r\n' < "$f" 2>/dev/null)
    [ -n "$c" ] || c=000
    [ "$c" = "200" ] && OKN=$((OKN + 1)) || ERRN=$((ERRN + 1))
done
[ "$OKN" -eq 30 ] && ok "D1 30 个并发请求全部 200" \
                  || bad "D1 30 个并发请求全部 200" "成功 $OKN / 失败 $ERRN"

FD1=0; TH1=0
[ -n "$PID" ] && [ -d "/proc/$PID/fd" ]   && FD1=$(ls /proc/$PID/fd | wc -l)
[ -n "$PID" ] && [ -d "/proc/$PID/task" ] && TH1=$(ls /proc/$PID/task | wc -l)
if [ -n "$PID" ]; then
    [ $((FD1 - FD0)) -le 5 ] && ok "D2 压测后 fd 数回落（$FD0 -> $FD1）" \
                             || bad "D2 压测后 fd 数回落" "$FD0 -> $FD1，疑似 fd 泄漏或重复投递"
    [ "$TH1" -eq "$TH0" ] && ok "D3 线程数稳定（$TH0）" \
                           || bad "D3 线程数稳定" "$TH0 -> $TH1"
else
    note "D2/D3 跳过：服务器不是本脚本启动的，读不到 /proc"
fi

echo
echo "--- 阶段 E：退出 ---"
if [ -n "$PID" ]; then
    kill -INT "$PID" 2>/dev/null
    sleep 1
    if kill -0 "$PID" 2>/dev/null; then
        bad "E1 SIGINT 能优雅退出" "进程仍在（检查 g_stop 标志位与 epoll_wait 超时是否生效）"
    else
        ok "E1 SIGINT 能优雅退出"
    fi
else
    note "E1 跳过：服务器不是本脚本启动的"
fi

echo
echo "---- PASS=$PASS FAIL=$FAIL ----"
note "服务器日志：$LOG"
note "出现 FAIL 时先确认测的是 ./build/httpd（而不是遗留的旧二进制），再看具体阶段"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1

// ThreadPool 专项自测程序（独立于工程，不加入 Http_epoll.vcxproj）
// 编译：g++ -std=c++14 -pthread -Wall -Wextra -I. tests/thread_pool_test.cpp thread_pool.cpp -o tp_test
// 运行：timeout 30s ./tp_test   （Windows 下直接 tp_test.exe）
// 退出码 0 = 全部通过；非 0 = 有用例失败

#include "thread_pool.h"

#include <atomic>
#include <chrono>
#include <future>
#include <iostream>
#include <set>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

static int g_pass = 0;
static int g_fail = 0;

static void check(bool ok, const std::string& name, const std::string& note = "") {
    if (ok) {
        ++g_pass;
        std::cout << "[PASS] " << name << "\n";
    } else {
        ++g_fail;
        std::cout << "[FAIL] " << name;
        if (!note.empty()) std::cout << "  <- " << note;
        std::cout << "\n";
    }
}

// T1 结果正确性：future 能拿回返回值，参数绑定正确
static void test_result() {
    ThreadPool pool(4);
    std::vector<std::future<int>> fs;
    for (int i = 0; i < 8; ++i)
        fs.push_back(pool.enqueue([i] { return i * i; }));
    bool ok = true;
    for (int i = 0; i < 8; ++i)
        if (fs[i].get() != i * i) ok = false;
    check(ok, "T1 future 返回正确结果", "任务未执行或参数绑定错误");
}

// T2 并发度：确实创建了 N 个工作线程
static void test_worker_count() {
    const int N = 4;
    ThreadPool pool(N);
    std::vector<std::future<std::thread::id>> fs;
    for (int i = 0; i < 200; ++i) {
        fs.push_back(pool.enqueue([] {
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
            return std::this_thread::get_id();
        }));
    }
    std::set<std::thread::id> ids;
    for (auto& f : fs) ids.insert(f.get());
    check(ids.size() == static_cast<size_t>(N), "T2 工作线程数 = N",
          "实际 " + std::to_string(ids.size()) + " 个不同线程");
}

// T3 线程复用：任务数远大于线程数时，线程数不增长
static void test_thread_reuse() {
    const int N = 4;
    const int TASKS = 500;
    ThreadPool pool(N);
    std::vector<std::future<std::thread::id>> fs;
    for (int i = 0; i < TASKS; ++i)
        fs.push_back(pool.enqueue([] { return std::this_thread::get_id(); }));
    std::set<std::thread::id> ids;
    for (auto& f : fs) ids.insert(f.get());
    check(ids.size() <= static_cast<size_t>(N) && ids.size() >= 2,
          "T3 线程复用（任务 " + std::to_string(TASKS) + " 个，线程不增长）",
          "实际 " + std::to_string(ids.size()) + " 个不同线程");
}

// T4 不丢任务：1000 个任务全部执行
static void test_no_task_loss() {
    const int N = 1000;
    std::atomic<int> counter{0};
    ThreadPool pool(8);
    std::vector<std::future<void>> fs;
    for (int i = 0; i < N; ++i)
        fs.push_back(pool.enqueue([&counter] { ++counter; }));
    for (auto& f : fs) f.get();
    check(counter.load() == N, "T4 1000 个任务无丢失",
          "实际完成 " + std::to_string(counter.load()));
}

// T5 void 任务：future<void>.get() 会阻塞到任务真正完成
// （项目里 handle_client_request 正是 void，这条最贴近实际用法）
static void test_void_wait() {
    ThreadPool pool(2);
    std::atomic<bool> done{false};
    auto f = pool.enqueue([&done] {
        std::this_thread::sleep_for(std::chrono::milliseconds(30));
        done.store(true);
    });
    f.get();
    check(done.load(), "T5 future<void> 阻塞到任务完成", "get() 提前返回");
}

// T6 异常传播：任务抛出的异常经 future 重新抛出
static void test_exception() {
    ThreadPool pool(2);
    auto f = pool.enqueue([]() -> int { throw std::runtime_error("boom"); });
    bool caught = false;
    try { (void)f.get(); }
    catch (const std::runtime_error&) { caught = true; }
    check(caught, "T6 任务异常经 future 抛出", "异常被静默吞掉");
}

// T7 析构：排空剩余任务后再退出，且不死锁
static void test_drain_on_destruct() {
    const int N = 40;
    std::atomic<int> done{0};
    {
        ThreadPool pool(4);
        for (int i = 0; i < N; ++i) {
            pool.enqueue([&done] {
                std::this_thread::sleep_for(std::chrono::milliseconds(5));
                ++done;
            });
        }
    } // 池在此析构，应等待队列排空
    check(done.load() == N, "T7 析构排空队列且不死锁",
          "实际完成 " + std::to_string(done.load()));
}

// T8 多生产者：4 个线程同时 enqueue，验证队列锁与非竞态
static void test_multi_producer() {
    const int PRODUCERS = 4;
    const int PER = 250;
    std::atomic<int> counter{0};
    ThreadPool pool(8);
    std::vector<std::thread> producers;
    for (int p = 0; p < PRODUCERS; ++p) {
        producers.emplace_back([&pool, &counter, PER] {
            std::vector<std::future<void>> fs;
            for (int i = 0; i < PER; ++i)
                fs.push_back(pool.enqueue([&counter] { ++counter; }));
            for (auto& f : fs) f.get();
        });
    }
    for (auto& t : producers) t.join();
    check(counter.load() == PRODUCERS * PER, "T8 多生产者并发提交无竞态",
          "实际 " + std::to_string(counter.load()));
}

// T9 已知缺陷复现（不计入 PASS/FAIL）：threads=0 时任务永不执行
static void test_zero_threads_known_issue() {
    ThreadPool pool(0);
    auto f = pool.enqueue([] { return 42; });
    bool timed_out = (f.wait_for(std::chrono::milliseconds(300))
                      == std::future_status::timeout);
    std::cout << "[INFO] T9 threads=0: "
              << (timed_out ? "已复现已知缺陷（任务永不执行，符合当前代码预期）"
                            : "已修复（构造函数里做了兜底）")
              << "\n";
}

int main() {
    std::cout << "==== ThreadPool self-test ====\n";
    test_result();
    test_worker_count();
    test_thread_reuse();
    test_no_task_loss();
    test_void_wait();
    test_exception();
    test_drain_on_destruct();
    test_multi_producer();
    test_zero_threads_known_issue();
    std::cout << "---- PASS=" << g_pass << "  FAIL=" << g_fail << " ----\n";
    return g_fail == 0 ? 0 : 1;
}

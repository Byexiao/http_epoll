#pragma once
#ifndef THREAD_POOL_H
#define THREAD_POOL_H

#include <vector> // workers 容器
#include <queue> // tasks 任务队列
#include <memory>
#include <thread>
#include <mutex>
#include <condition_variable>
#include <future>
#include <functional>
#include <stdexcept>

using namespace std;

class ThreadPool {
public:
	explicit ThreadPool(size_t threads); // 禁止隐式转换
	~ThreadPool();  // 析构函数

	// 核心API：提交任意可调用对象 + 参数， 返回 future 拿结果
	// F 捕获函数类型 Args...捕获参数类型包
	template<typename F, typename... Args>
	auto enqueue(F&& f, Args&&... args)
		-> future<typename result_of<F(Args...)>::type>;
		// 使用future<...> 线程池异步执行，不能直接返回结果

private:
	vector<thread> workers; // 工作线程集合
	queue<function<void()>> tasks; // 无界任务队列
	mutex queue_mutex; // 保护队列
	condition_variable condition; // 等待/唤醒
	bool stop; // 停止标志
};

// ====== enqueue 必须在头文件中完整定义（模板规则）======
template<typename F, typename... Args>

auto ThreadPool::enqueue(F&& f, Args&&... args)
->future<typename result_of<F(Args...)>::type>
{
	using return_type = typename result_of<F(Args...)>::type;

	// 绑定参数 包装任务 堆上分配空间
	auto task = make_shared<packaged_task<return_type()>>(
		std::bind(forward<F>(f), forward<Args>(args)...)
	);

	// 获取异步凭证
	future<return_type> res = task->get_future();

	{
		unique_lock<mutex> lock(queue_mutex);
		if (stop)
			throw runtime_error("enqueue on stopped ThreadPool");

		// lambda无参无返回定义签名为void()
		// emplace把lambda传入std::function<void()>对象时完成类型擦除
		tasks.emplace([task]() {(*task)();});
	}

	// 唤醒一个空闲线程去消费（放在锁外，避免持锁通知）
	condition.notify_one();
	return res;
}

#endif

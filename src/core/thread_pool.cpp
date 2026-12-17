#include "thread_pool.h"

// 构造函数：预创建 N 个待命线程
ThreadPool::ThreadPool(size_t threads) : stop(false) {
	for (size_t i = 0; i < threads; ++i) {
		workers.emplace_back([this] {
			// 每个线程跑一个永续循环，线程复用本质
			for (;;){
				function<void()> task; // 准备容器

			// 作用域{}：控制互斥锁生命周期
				{
					unique_lock<mutex> lock(this->queue_mutex);

				// 【核心】带谓词的 wait：
				// 谓词返回 false：休眠。不耗CPU
				// 谓词返回 true ：醒来继续往下
				// 必须传谓词！否则会因为「虚假唤醒」误判出队失败
					this->condition.wait(lock,[this] {
					// 停止 或 有任务 就返回
						return this->stop || !this->tasks.empty();
					});

					// 退出条件：收到停止信号 且 队列已清空
					if (this->stop && this->tasks.empty())
						return;

					// move 取出任务，避免拷贝大对象
					task = move(this->tasks.front());
					this->tasks.pop();
				}
				// 锁在上面作用域结束自动释放，此处执行耗时业务
				task();
			}
		});
	}
}

// ====== 析构函数：优雅停机（RAII） ======
ThreadPool::~ThreadPool() {
	{
		unique_lock<mutex> lock(queue_mutex);
		stop = true; // 停止位改成true
	}
	// notify_all 并非 notify_one：让所有待命线程都醒来检查退出条件
	condition.notify_all();

	// join 回收全部线程，防止主程序退出时后台线程仍在运行造成崩溃
	for (thread& worker : workers) {
		worker.join();
	}
}
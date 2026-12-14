// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_WORKER_POOL_H
#define TERRAIN3D_WORKER_POOL_H

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>

#include "terrain_3d_interfaces.h"

/**
 * Bounded background worker thread pool for off-thread terrain tasks
 * (e.g. collision heightfield rotation and min/max computation).
 */
class Terrain3DWorkerPool {
private:
	struct QueuedTask {
		Terrain3DAsyncJobPtr handle;
		std::function<void()> fn;
	};

	size_t _max_queue_size = 4096;
	std::vector<std::thread> _workers;
	std::deque<QueuedTask> _queue;
	mutable std::mutex _mutex;
	std::condition_variable _cv_worker;
	std::condition_variable _cv_not_full;
	std::condition_variable _cv_idle;

	std::atomic<uint64_t> _next_job_id{ 1 };
	std::atomic<uint32_t> _pending_count{ 0 };
	uint32_t _active_workers = 0;
	bool _stopping = false;

	void _worker_loop();

public:
	explicit Terrain3DWorkerPool(size_t p_thread_count = 0, size_t p_max_queue_size = 4096);
	~Terrain3DWorkerPool();

	Terrain3DWorkerPool(const Terrain3DWorkerPool &) = delete;
	Terrain3DWorkerPool &operator=(const Terrain3DWorkerPool &) = delete;

	Terrain3DAsyncJobPtr submit(std::function<void()> p_task);
	void cancel_pending();
	void wait_idle();
	void shutdown();

	uint32_t pending_count() const { return _pending_count.load(std::memory_order_acquire); }
	size_t thread_count() const { return _workers.size(); }
	size_t max_queue_size() const { return _max_queue_size; }
	bool is_stopping() const;
};

#endif // TERRAIN3D_WORKER_POOL_H

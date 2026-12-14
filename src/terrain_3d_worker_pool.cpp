// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include "terrain_3d_worker_pool.h"

#include <algorithm>
#include <chrono>

Terrain3DWorkerPool::Terrain3DWorkerPool(size_t p_thread_count, size_t p_max_queue_size) {
	_max_queue_size = (p_max_queue_size > 0) ? p_max_queue_size : 1;

	if (p_thread_count == 0) {
		unsigned int hw = std::thread::hardware_concurrency();
		if (hw <= 1) {
			p_thread_count = 1;
		} else {
			p_thread_count = std::min<size_t>(4, static_cast<size_t>(hw - 1));
		}
	}

	_workers.reserve(p_thread_count);
	for (size_t i = 0; i < p_thread_count; ++i) {
		_workers.emplace_back(&Terrain3DWorkerPool::_worker_loop, this);
	}
}

Terrain3DWorkerPool::~Terrain3DWorkerPool() {
	shutdown();
}

void Terrain3DWorkerPool::_worker_loop() {
	while (true) {
		QueuedTask task;
		{
			std::unique_lock<std::mutex> lock(_mutex);
			_cv_worker.wait(lock, [this]() { return _stopping || !_queue.empty(); });
			if (_stopping && _queue.empty()) {
				return;
			}
			task = std::move(_queue.front());
			_queue.pop_front();
			++_active_workers;
		}
		_cv_not_full.notify_one();

		if (task.handle && task.handle->cancel_requested.load(std::memory_order_acquire)) {
			task.handle->state.store(Terrain3DAsyncJobHandle::CANCELLED, std::memory_order_release);
		} else {
			if (task.handle) {
				task.handle->state.store(Terrain3DAsyncJobHandle::RUNNING, std::memory_order_release);
			}
			auto t0 = std::chrono::steady_clock::now();
			if (task.fn) {
				task.fn();
			}
			auto t1 = std::chrono::steady_clock::now();
			uint64_t us = static_cast<uint64_t>(
					std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count());
			if (task.handle) {
				task.handle->latency_us.store(us, std::memory_order_release);
				auto final_state = task.handle->cancel_requested.load(std::memory_order_acquire)
						? Terrain3DAsyncJobHandle::CANCELLED
						: Terrain3DAsyncJobHandle::COMPLETED;
				task.handle->state.store(final_state, std::memory_order_release);
			}
		}

		{
			std::lock_guard<std::mutex> lock(_mutex);
			--_active_workers;
			_pending_count.fetch_sub(1, std::memory_order_release);
			if (_queue.empty() && _active_workers == 0) {
				_cv_idle.notify_all();
			}
		}
	}
}

Terrain3DAsyncJobPtr Terrain3DWorkerPool::submit(std::function<void()> p_task) {
	Terrain3DAsyncJobPtr handle = std::make_shared<Terrain3DAsyncJobHandle>();
	handle->id = _next_job_id.fetch_add(1, std::memory_order_relaxed);
	if (!p_task) {
		handle->state.store(Terrain3DAsyncJobHandle::FAILED, std::memory_order_release);
		return handle;
	}

	{
		std::unique_lock<std::mutex> lock(_mutex);
		_cv_not_full.wait(lock, [this]() { return _stopping || _queue.size() < _max_queue_size; });
		if (_stopping) {
			handle->state.store(Terrain3DAsyncJobHandle::CANCELLED, std::memory_order_release);
			return handle;
		}
		_pending_count.fetch_add(1, std::memory_order_release);
		handle->state.store(Terrain3DAsyncJobHandle::PENDING, std::memory_order_release);
		_queue.push_back(QueuedTask{ handle, std::move(p_task) });
	}
	_cv_worker.notify_one();
	return handle;
}

void Terrain3DWorkerPool::cancel_pending() {
	std::deque<QueuedTask> discarded;
	{
		std::lock_guard<std::mutex> lock(_mutex);
		discarded.swap(_queue);
		if (!discarded.empty()) {
			_pending_count.fetch_sub(static_cast<uint32_t>(discarded.size()), std::memory_order_release);
		}
		if (_active_workers == 0) {
			_cv_idle.notify_all();
		}
	}
	for (auto &task : discarded) {
		if (task.handle) {
			task.handle->request_cancel();
			task.handle->state.store(Terrain3DAsyncJobHandle::CANCELLED, std::memory_order_release);
		}
	}
	_cv_not_full.notify_all();
}

void Terrain3DWorkerPool::wait_idle() {
	std::unique_lock<std::mutex> lock(_mutex);
	_cv_idle.wait(lock, [this]() { return _queue.empty() && _active_workers == 0; });
}

void Terrain3DWorkerPool::shutdown() {
	std::vector<std::thread> workers_to_join;
	std::deque<QueuedTask> discarded;
	{
		std::lock_guard<std::mutex> lock(_mutex);
		if (_stopping && _workers.empty()) {
			return;
		}
		_stopping = true;
		discarded.swap(_queue);
		if (!discarded.empty()) {
			_pending_count.fetch_sub(static_cast<uint32_t>(discarded.size()), std::memory_order_release);
		}
		workers_to_join.swap(_workers);
	}
	for (auto &task : discarded) {
		if (task.handle) {
			task.handle->request_cancel();
			task.handle->state.store(Terrain3DAsyncJobHandle::CANCELLED, std::memory_order_release);
		}
	}
	_cv_worker.notify_all();
	_cv_not_full.notify_all();
	for (std::thread &t : workers_to_join) {
		if (t.joinable()) {
			t.join();
		}
	}
	{
		std::lock_guard<std::mutex> lock(_mutex);
		_cv_idle.notify_all();
	}
}

bool Terrain3DWorkerPool::is_stopping() const {
	std::lock_guard<std::mutex> lock(_mutex);
	return _stopping;
}

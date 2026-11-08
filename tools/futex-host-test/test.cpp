/*
 * Runs Renguin's futex implementation (haiku/.../renguin/futex.cpp) as an
 * ordinary Linux program, against the Haiku stand-ins in shim/, and races it
 * from many threads. Meant to be built with -fsanitize=thread and
 * -fsanitize=address as well; see run.sh.
 *
 * This checks the queueing logic: value check under the bucket lock, wakeups,
 * bitsets, requeue (including a requeued waiter timing out from its new
 * bucket), wake-op, timeouts, team isolation. It does not check the Haiku
 * APIs themselves; tools/check-module.sh and the tests on Haiku do that.
 */
#include "renguin.h"
#include "linux_defs.h"

#include <atomic>
#include <functional>
#include <cstdlib>
#include <thread>
#include <vector>
#include <unistd.h>

thread_local Thread gShimThread;
static Team sTeams[2] = { { 100 }, { 200 } };

status_t
renguin_copy_in(void* to, uint64 from, size_t size)
{
	if (!IS_USER_ADDRESS(from))
		return B_BAD_ADDRESS;
	if (size == 4 && (from & 3) == 0) {
		uint32 value = __atomic_load_n((uint32*)from, __ATOMIC_SEQ_CST);
		memcpy(to, &value, 4);
	} else {
		memcpy(to, (const void*)from, size);
	}
	return B_OK;
}

status_t
renguin_user_atomic_cmpxchg(uint64 address, uint32 expected, uint32 newValue,
	uint32* _oldValue)
{
	if (!IS_USER_ADDRESS(address) || (address & 3) != 0)
		return B_BAD_ADDRESS;
	uint32 seen = expected;
	__atomic_compare_exchange_n((uint32*)address, &seen, newValue, false,
		__ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
	*_oldValue = seen;
	return B_OK;
}

enum {
	WAIT = 0, WAKE = 1, REQUEUE = 3, CMP_REQUEUE = 4, WAKE_OP = 5,
	LOCK_PI = 6, WAIT_BITSET = 9, WAKE_BITSET = 10, PRIVATE = 128,
	CLOCK_RT = 256,
};
#define FUTEX_OP(op, oparg, cmp, cmparg) \
	((uint32)(((op) & 0xf) << 28) | (((cmp) & 0xf) << 24) \
		| (((oparg) & 0xfff) << 12) | ((cmparg) & 0xfff))

static void use_team(int index) { gShimThread.team = &sTeams[index]; }

static int64 fx(volatile int* word, int op, int value,
	const void* timeoutOrValue2 = NULL, volatile int* word2 = NULL,
	int value3 = 0)
{
	return renguin_sys_futex((uint64)(addr_t)word, (uint64)op,
		(uint64)(uint32)value, (uint64)(addr_t)timeoutOrValue2,
		(uint64)(addr_t)word2, (uint64)(uint32)value3);
}

static int ld(volatile int* p) { return __atomic_load_n(p, __ATOMIC_SEQ_CST); }
static void st(volatile int* p, int v) { __atomic_store_n(p, v, __ATOMIC_SEQ_CST); }
static int cas(volatile int* p, int expected, int desired)
{
	__atomic_compare_exchange_n(p, &expected, desired, false,
		__ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
	return expected;
}
static int xchg(volatile int* p, int v)
	{ return __atomic_exchange_n(p, v, __ATOMIC_SEQ_CST); }

static int sFailures;
#define CHECK(cond) do { \
	if (!(cond)) { \
		fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); \
		sFailures++; \
	} \
} while (0)

static void sleep_ms(int ms) { usleep(ms * 1000); }

static std::thread spawn(int team, std::function<void()> fn)
{
	return std::thread([team, fn] { use_team(team); fn(); });
}


static void test_basics()
{
	alignas(8) static volatile int word = 5;
	CHECK(fx(&word, WAIT, 6) == -LX_EAGAIN);
	CHECK(fx(&word, WAKE, 1) == 0);
	CHECK(fx((volatile int*)((char*)&word + 1), WAKE, 1) == -LX_EINVAL);
	CHECK(fx((volatile int*)16, WAKE, 1) == -LX_EFAULT);
	CHECK(fx(&word, WAIT_BITSET, 5, NULL, NULL, 0) == -LX_EINVAL);
	CHECK(fx(&word, WAKE_BITSET, 1, NULL, NULL, 0) == -LX_EINVAL);
	CHECK(fx(&word, LOCK_PI, 0) == -LX_ENOSYS);
	CHECK(fx(&word, WAKE | CLOCK_RT, 1) == -LX_ENOSYS);
	CHECK(fx(&word, 99, 0) == -LX_ENOSYS);

	int64 bad[2] = { 0, 1000000000 };
	CHECK(fx(&word, WAIT, 5, bad) == -LX_EINVAL);
	int64 negative[2] = { -1, 0 };
	CHECK(fx(&word, WAIT, 5, negative) == -LX_EINVAL);
	CHECK(fx(&word, WAIT, 5, (void*)8) == -LX_EFAULT);

	int64 rel[2] = { 0, 20000000 };
	bigtime_t start = shim_now(CLOCK_MONOTONIC);
	CHECK(fx(&word, WAIT | PRIVATE, 5, rel) == -LX_ETIMEDOUT);
	CHECK(shim_now(CLOCK_MONOTONIC) - start >= 19000);

	int64 zero[2] = { 0, 0 };
	CHECK(fx(&word, WAIT, 5, zero) == -LX_ETIMEDOUT);

	int64 past[2] = { 0, 1 };
	CHECK(fx(&word, WAIT_BITSET, 5, past, NULL, -1) == -LX_ETIMEDOUT);

	bigtime_t now = shim_now(CLOCK_REALTIME) + 30000;
	int64 absRt[2] = { now / 1000000, (now % 1000000) * 1000 };
	start = shim_now(CLOCK_MONOTONIC);
	CHECK(fx(&word, WAIT_BITSET | CLOCK_RT, 5, absRt, NULL, -1)
		== -LX_ETIMEDOUT);
	CHECK(shim_now(CLOCK_MONOTONIC) - start >= 25000);

	bigtime_t mono = shim_now(CLOCK_MONOTONIC) + 30000;
	int64 absMono[2] = { mono / 1000000, (mono % 1000000) * 1000 };
	start = shim_now(CLOCK_MONOTONIC);
	CHECK(fx(&word, WAIT_BITSET, 5, absMono, NULL, -1) == -LX_ETIMEDOUT);
	CHECK(shim_now(CLOCK_MONOTONIC) - start >= 25000);

	// "Forever" deadlines do not overflow into the past.
	int64 huge[2] = { INT64_MAX / 2, 0 };
	alignas(4) static volatile int hugeWord = 0;
	std::thread waiter = spawn(0, [&] {
		CHECK(fx(&hugeWord, WAIT, 0, huge) == 0);
	});
	int woken = 0;
	for (int i = 0; i < 2000 && woken == 0; i++) {
		woken = (int)fx(&hugeWord, WAKE, 1);
		if (woken == 0)
			sleep_ms(1);
	}
	CHECK(woken == 1);
	waiter.join();
}


static void test_ping_pong()
{
	alignas(4) static volatile int ball = 0;
	const int rounds = 20000;
	std::thread other = spawn(0, [&] {
		for (int i = 0; i < rounds; i++) {
			while (ld(&ball) != 1)
				fx(&ball, WAIT | PRIVATE, 0);
			st(&ball, 0);
			fx(&ball, WAKE | PRIVATE, 1);
		}
	});
	for (int i = 0; i < rounds; i++) {
		st(&ball, 1);
		fx(&ball, WAKE | PRIVATE, 1);
		while (ld(&ball) != 0)
			fx(&ball, WAIT | PRIVATE, 1);
	}
	other.join();
}


// Ulrich Drepper's futex mutex ("Futexes Are Tricky", mutex3).
static void lock_mutex(volatile int* m)
{
	int c = cas(m, 0, 1);
	if (c == 0)
		return;
	if (c != 2)
		c = xchg(m, 2);
	while (c != 0) {
		fx(m, WAIT | PRIVATE, 2);
		c = xchg(m, 2);
	}
}

static void unlock_mutex(volatile int* m)
{
	if (__atomic_fetch_sub(m, 1, __ATOMIC_SEQ_CST) != 1) {
		st(m, 0);
		fx(m, WAKE | PRIVATE, 1);
	}
}

static void test_mutex()
{
	alignas(4) static volatile int m = 0;
	static long counter = 0;
	std::vector<std::thread> threads;
	for (int t = 0; t < 8; t++) {
		threads.push_back(spawn(0, [&] {
			for (int i = 0; i < 20000; i++) {
				lock_mutex(&m);
				counter++;
				unlock_mutex(&m);
			}
		}));
	}
	for (auto& t : threads)
		t.join();
	CHECK(counter == 8 * 20000);
}


static void test_bitset()
{
	alignas(4) static volatile int word = 0;
	static std::atomic<int> doneA(0), doneB(0);
	std::thread a = spawn(0, [&] {
		CHECK(fx(&word, WAIT_BITSET, 0, NULL, NULL, 1) == 0);
		doneA = 1;
	});
	std::thread b = spawn(0, [&] {
		CHECK(fx(&word, WAIT_BITSET, 0, NULL, NULL, 2) == 0);
		doneB = 1;
	});
	int woken = 0;
	for (int i = 0; i < 2000 && woken == 0; i++) {
		woken = (int)fx(&word, WAKE_BITSET, 10, NULL, NULL, 2);
		if (woken == 0)
			sleep_ms(1);
	}
	CHECK(woken == 1);
	b.join();
	CHECK(doneB == 1);
	sleep_ms(20);
	CHECK(doneA == 0);
	woken = 0;
	for (int i = 0; i < 2000 && woken == 0; i++) {
		woken = (int)fx(&word, WAKE, 10);	// matches any bitset
		if (woken == 0)
			sleep_ms(1);
	}
	CHECK(woken == 1);
	a.join();
}


static void test_team_isolation()
{
	alignas(4) static volatile int word = 0;
	std::thread waiter = spawn(1, [&] { CHECK(fx(&word, WAIT, 0) == 0); });
	sleep_ms(30);
	use_team(0);
	CHECK(fx(&word, WAKE, 10) == 0);		// another team's futex
	CHECK(renguin_futex_wake(100, (addr_t)&word, 10) == 0);
	int woken = 0;
	for (int i = 0; i < 2000 && woken == 0; i++) {
		woken = renguin_futex_wake(200, (addr_t)&word, 1);
		if (woken == 0)
			sleep_ms(1);
	}
	CHECK(woken == 1);
	waiter.join();
}


/*	A waiter requeued to another futex times out there: it must find and
	leave its new bucket, and nothing may be left behind. Several address
	pairs, so that some of them land in different buckets. */
static void test_requeue_timeout()
{
	alignas(64) static volatile int words[16][16];
	for (int pair = 0; pair < 8; pair++) {
		volatile int* from = &words[pair * 2][0];
		volatile int* to = &words[pair * 2 + 1][0];
		std::thread waiter = spawn(0, [&] {
			int64 timeout[2] = { 0, 200000000 };
			CHECK(fx(from, WAIT, 0, timeout) == -LX_ETIMEDOUT);
		});
		int moved = 0;
		for (int i = 0; i < 2000 && moved == 0; i++) {
			moved = (int)fx(from, CMP_REQUEUE, 0, (void*)1L, to, 0);
			if (moved == 0)
				sleep_ms(1);
		}
		CHECK(moved == 1);
		waiter.join();
		CHECK(fx(to, WAKE, 10) == 0);
		CHECK(fx(from, WAKE, 10) == 0);
	}
}


static void test_requeue_wake()
{
	alignas(4) static volatile int from = 0;
	alignas(4) static volatile int to = 0;
	static std::atomic<int> released(0);
	std::vector<std::thread> waiters;
	for (int i = 0; i < 4; i++) {
		waiters.push_back(spawn(0, [&] {
			while (!released)
				fx(&from, WAIT, 0);
		}));
	}
	CHECK(fx(&from, CMP_REQUEUE, 0, (void*)4L, &to, 1) == -LX_EAGAIN);
	CHECK(fx(&from, CMP_REQUEUE, -1, (void*)4L, &to, 0) == -LX_EINVAL);

	// Move all four (none woken), as they arrive.
	int moved = 0;
	for (int i = 0; i < 4000 && moved < 4; i++) {
		int64 r = fx(&from, CMP_REQUEUE, 0, (void*)4L, &to, 0);
		if (r > 0)
			moved += (int)r;
		else
			sleep_ms(1);
	}
	CHECK(moved == 4);
	CHECK(fx(&from, WAKE, 10) == 0);		// nobody left on the source

	// Wake one through the target, and move nobody back: the count covers
	// woken plus requeued.
	CHECK(fx(&to, CMP_REQUEUE, 1, (void*)0L, &from, 0) == 1);

	released = 1;
	int woken = 1;
	for (int i = 0; i < 4000 && woken < 4; i++) {
		int64 r = fx(&to, WAKE, 1);
		if (r > 0)
			woken += (int)r;
		else
			sleep_ms(1);
	}
	CHECK(woken == 4);
	// The first woken waiter may have queued on "from" again before it saw
	// "released"; wake it there.
	for (int i = 0; i < 50; i++) {
		fx(&from, WAKE, 10);
		sleep_ms(1);
	}
	for (auto& w : waiters)
		w.join();
	CHECK(fx(&to, WAKE, 10) == 0);
	CHECK(fx(&from, WAKE, 10) == 0);
}


static void test_wake_op()
{
	alignas(4) static volatile int word = 0;
	alignas(4) static volatile int other = 4;
	CHECK(fx(&word, WAKE_OP, 1, (void*)1L, &other,
		FUTEX_OP(1, 3, 0, 4)) == 0);			// ADD 3 if ==4
	CHECK(ld(&other) == 7);
	CHECK(fx(&word, WAKE_OP, 1, (void*)1L, &other,
		FUTEX_OP(2 | 8, 4, 0, 0)) == 0);		// OR 1<<4
	CHECK(ld(&other) == 23);
	CHECK(fx(&word, WAKE_OP, 1, (void*)1L, &other,
		FUTEX_OP(3, 3, 0, 0)) == 0);			// ANDN 3
	CHECK(ld(&other) == 20);
	CHECK(fx(&word, WAKE_OP, 1, (void*)1L, &other,
		FUTEX_OP(4, 0xfff, 0, 0)) == 0);		// XOR -1 (sign-extended)
	CHECK(ld(&other) == ~20);
	CHECK(fx(&word, WAKE_OP, 1, (void*)1L, &other,
		FUTEX_OP(7, 0, 0, 0)) == -LX_ENOSYS);	// bad op
	CHECK(fx(&word, WAKE_OP, 1, (void*)1L, &other,
		FUTEX_OP(0, 0, 9, 0)) == -LX_ENOSYS);	// bad compare
	CHECK(fx(&word, WAKE_OP, 1, (void*)1L, (volatile int*)8,
		FUTEX_OP(0, 0, 0, 0)) == -LX_EFAULT);

	// Wakes on both words when the comparison holds.
	alignas(4) static volatile int second = 0;
	std::thread w1 = spawn(0, [&] { fx(&word, WAIT, 0); });
	std::thread w2 = spawn(0, [&] { fx(&second, WAIT, 0); });
	int woken = 0;
	for (int i = 0; i < 4000 && woken < 2; i++) {
		int64 r = fx(&word, WAKE_OP, 1, (void*)1L, &second,
			FUTEX_OP(0, 0, 0, 0));				// SET 0 (unchanged), ==0
		if (r > 0)
			woken += (int)r;
		else
			sleep_ms(1);
	}
	CHECK(woken == 2);
	w1.join();
	w2.join();

	// No wake on the second word when the comparison fails.
	std::thread w3 = spawn(0, [&] { fx(&second, WAIT, 0); });
	sleep_ms(30);
	CHECK(fx(&word, WAKE_OP, 1, (void*)1L, &second,
		FUTEX_OP(0, 0, 1, 0)) == 0);			// SET 0, !=0 fails
	st(&second, 1);
	int last = 0;
	for (int i = 0; i < 2000 && last == 0; i++) {
		last = (int)fx(&second, WAKE, 1);
		if (last == 0)
			sleep_ms(1);
	}
	w3.join();
}


/*	Timeouts racing wakeups: waiters with tiny timeouts while another thread
	wakes the same word as fast as it can. Every wait must end with 0,
	ETIMEDOUT or EAGAIN, and nothing may be left queued. */
static void test_timeout_races()
{
	alignas(4) static volatile int word = 0;
	static std::atomic<int> stop(0);
	std::vector<std::thread> threads;
	for (int t = 0; t < 6; t++) {
		threads.push_back(spawn(0, [&, t] {
			for (int i = 0; i < 3000; i++) {
				int64 timeout[2] = { 0, (int64)((i + t) % 50) * 1000 };
				int64 r = fx(&word, WAIT, 0, timeout);
				CHECK(r == 0 || r == -LX_ETIMEDOUT || r == -LX_EAGAIN);
			}
		}));
	}
	std::thread waker = spawn(0, [&] {
		while (!stop)
			fx(&word, WAKE, 1 + (rand() % 3));
	});
	for (auto& t : threads)
		t.join();
	stop = 1;
	waker.join();
	CHECK(fx(&word, WAKE, 100) == 0);
}


int main()
{
	use_team(0);
	renguin_futex_init();
	test_basics();
	test_ping_pong();
	test_mutex();
	test_bitset();
	test_team_isolation();
	test_requeue_timeout();
	test_requeue_wake();
	test_wake_op();
	test_timeout_races();
	renguin_futex_uninit();
	if (sFailures != 0) {
		printf("%d failures\n", sFailures);
		return 1;
	}
	printf("futex host test: ok\n");
	return 0;
}

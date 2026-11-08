/* Minimal stand-ins for the Haiku kernel APIs futex.cpp uses, so that its
   queueing logic can run (and be raced) as an ordinary Linux program. */
#ifndef RENGUIN_FUTEX_SHIM_H
#define RENGUIN_FUTEX_SHIM_H

#include <errno.h>
#include <inttypes.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

typedef int8_t int8; typedef uint8_t uint8;
typedef int16_t int16; typedef uint16_t uint16;
typedef int32_t int32; typedef uint32_t uint32;
typedef int64_t int64; typedef uint64_t uint64;
typedef int32 status_t; typedef int64 bigtime_t; typedef uintptr_t addr_t;
typedef int32 team_id; typedef int32 thread_id; typedef long ssize_t_;

#define B_OK				0
#define B_NO_MEMORY			(-2147483646)
#define B_BAD_ADDRESS		(-2147478783)
#define B_TIMED_OUT			(-2147483639)
#define B_WOULD_BLOCK		(-2147483637)
#define B_INTERRUPTED		(-2147483638)
#define B_NOT_SUPPORTED		(-2147479015)
#define B_BUSY				(-2147483634)
#define B_CAN_INTERRUPT				0x01
#define B_RELATIVE_TIMEOUT			0x08
#define B_ABSOLUTE_TIMEOUT			0x10
#define B_ABSOLUTE_REAL_TIME_TIMEOUT	0x50
#define B_INFINITE_TIMEOUT			INT64_MAX
#define B_PRId32 PRId32
#define B_PRIu32 PRIu32
#define IS_USER_ADDRESS(x)	((addr_t)(x) >= 4096)
#define dprintf(...) fprintf(stderr, __VA_ARGS__)

static inline bigtime_t shim_now(clockid_t clock)
{
	struct timespec ts;
	clock_gettime(clock, &ts);
	return (bigtime_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
}

struct mutex { pthread_mutex_t m; };
static inline void mutex_init(mutex* l, const char*) { pthread_mutex_init(&l->m, NULL); }
static inline void mutex_destroy(mutex* l) { pthread_mutex_destroy(&l->m); }
static inline void mutex_lock(mutex* l) { pthread_mutex_lock(&l->m); }
static inline void mutex_unlock(mutex* l) { pthread_mutex_unlock(&l->m); }
struct MutexLocker {
	mutex* fLock;
	MutexLocker(mutex& l) : fLock(&l) { mutex_lock(fLock); }
	~MutexLocker() { mutex_unlock(fLock); }
};

template<typename T> static inline T* atomic_pointer_get(T* const* p)
	{ return __atomic_load_n(p, __ATOMIC_SEQ_CST); }
template<typename T> static inline void atomic_pointer_set(T** p, T* v)
	{ __atomic_store_n(p, v, __ATOMIC_SEQ_CST); }
static inline int32 atomic_get_and_set(int32* p, int32 v)
	{ return __atomic_exchange_n(p, v, __ATOMIC_SEQ_CST); }

struct Team { team_id id; };
struct Thread { Team* team; };
extern thread_local Thread gShimThread;
static inline Thread* thread_get_current_thread() { return &gShimThread; }

/* ConditionVariable with Haiku's contract: an entry added before the
   notification sees it even if it calls Wait() afterwards. */
struct ConditionVariable;
struct ConditionVariableEntry {
	ConditionVariable* fVariable = NULL;
	status_t fStatus = 1;			/* 1: waiting */
	status_t Wait(uint32 flags, bigtime_t timeout);
};
struct ConditionVariable {
	pthread_mutex_t fLock;
	pthread_cond_t fCond;
	ConditionVariableEntry* fEntry;
	void Init(const void*, const char*)
	{
		pthread_mutex_init(&fLock, NULL);
		pthread_condattr_t attr;
		pthread_condattr_init(&attr);
		pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
		pthread_cond_init(&fCond, &attr);
		fEntry = NULL;
	}
	void Add(ConditionVariableEntry* entry)
	{
		pthread_mutex_lock(&fLock);
		entry->fVariable = this;
		entry->fStatus = 1;
		fEntry = entry;
		pthread_mutex_unlock(&fLock);
	}
	int32 NotifyAll(status_t status)
	{
		pthread_mutex_lock(&fLock);
		int32 count = 0;
		if (fEntry != NULL) {
			fEntry->fStatus = status;
			fEntry = NULL;
			count = 1;
			pthread_cond_broadcast(&fCond);
		}
		pthread_mutex_unlock(&fLock);
		return count;
	}
};
inline status_t ConditionVariableEntry::Wait(uint32 flags, bigtime_t timeout)
{
	ConditionVariable* v = fVariable;
	pthread_mutex_lock(&v->fLock);
	bigtime_t deadline = -1;
	if ((flags & B_RELATIVE_TIMEOUT) != 0) {
		if (timeout <= 0 && fStatus == 1) {
			v->fEntry = NULL;
			pthread_mutex_unlock(&v->fLock);
			return B_WOULD_BLOCK;
		}
		deadline = shim_now(CLOCK_MONOTONIC) + timeout;
	} else if ((flags & B_ABSOLUTE_REAL_TIME_TIMEOUT)
			== B_ABSOLUTE_REAL_TIME_TIMEOUT) {
		deadline = shim_now(CLOCK_MONOTONIC)
			+ (timeout - shim_now(CLOCK_REALTIME));
	} else if ((flags & B_ABSOLUTE_TIMEOUT) != 0) {
		deadline = timeout;
	}
	while (fStatus == 1) {
		if (deadline < 0) {
			pthread_cond_wait(&v->fCond, &v->fLock);
			continue;
		}
		struct timespec ts;
		ts.tv_sec = deadline / 1000000;
		ts.tv_nsec = (deadline % 1000000) * 1000;
		if (pthread_cond_timedwait(&v->fCond, &v->fLock, &ts) == ETIMEDOUT
			&& fStatus == 1) {
			v->fEntry = NULL;
			pthread_mutex_unlock(&v->fLock);
			return B_TIMED_OUT;
		}
	}
	status_t status = fStatus;
	pthread_mutex_unlock(&v->fLock);
	return status;
}

#endif

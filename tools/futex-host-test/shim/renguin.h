/* Host stand-in for the module header: just what futex.cpp needs. */
#include "shim.h"
static inline int64 renguin_encode(int64 r) { return r < 0 ? -22 : r; }
status_t renguin_copy_in(void* to, uint64 from, size_t size);
status_t renguin_user_atomic_cmpxchg(uint64 address, uint32 expected,
	uint32 newValue, uint32* _oldValue);
status_t renguin_futex_init();
void renguin_futex_uninit();
int64 renguin_sys_futex(uint64 address, uint64 op, uint64 value,
	uint64 timeout, uint64 address2, uint64 value3);
int32 renguin_futex_wake(team_id team, addr_t address, int32 count);

# Threads in real code, and what zct says today, 2026-12-24

`threads.zig.txt`, checked with zct `7168f5f`: no error. Three of its functions are wrong when run on their own, and two more can be.

| Function | The bug | zct |
|---|---|---|
| `race` | the main thread and a new one both add to `c.n` | silent; ThreadSanitizer reports a data race |
| `escapes` | a detached thread keeps a pointer to a local that ends | silent |
| `neverJoined` | the thread is neither joined nor detached | silent; ThreadSanitizer reports a thread leak |
| `Locked.bad` | writes `n` without the lock that `good` takes | silent |
| `Locked.forgets` | returns with the lock held | silent |

## Where threads start

`starts.txt` lists the 63 places in five of the six projects, tests included; zigimg has none. About 15 were read, with what they share:

- **Handed over and waited for**: `future.await`, `group.await`, `thread.join`, `cancel`. Common in libvaxis and zls.
- **A struct with a lock beside its data**: a queue or a pool with `mutex`, `head`, `tail`, as in http.zig's `thread_pool.zig`.
- **Atomic flags**: `*std.atomic.Value(bool)`, as websocket.zig's `timed_out`.
- **The thread kept in a field**, joined by a method such as `stop` or `disarm`: libvaxis `loop.zig`, ghostty `Surface.zig`.
- **Locks passed by hand**: websocket.zig's `server.zig` unlocks a mutex in a function that another part of the same function locked, and starts a thread in between.

Three forms start a thread in Zig 0.17.1: `std.Thread.spawn`, `async` and `concurrent` of `Io`, and those of `Io.Group`. The locks are `Io.Mutex` and `Io.RwLock`, and `std.atomic.Mutex`.

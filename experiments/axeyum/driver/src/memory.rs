//! A limit on the memory this program may ask for, as z3 has one (`-memory`).
//!
//! Axeyum has a limit of its own (`SolverConfig::memory_limit_mb`), and says what it does not reach
//! (`memory_budget.rs`, at b7cecdf420): it is looked at between steps, and what the program holds is
//! read only on Linux. It says too that a program may count every request where a library should
//! not. This is that. What is counted is what has been asked for and not given back; the memory in
//! use also has the threads' stacks, and what the system's allocator keeps. On a Mac, over the
//! questions of the `l4 prove` fixtures, it came to 2063 MB at most with a limit of 2048, and to 451
//! with one of 150 (2026-12-24).
use std::alloc::{GlobalAlloc, Layout, System};
use std::sync::atomic::{AtomicUsize, Ordering};

struct Counted;

#[global_allocator]
static COUNTED: Counted = Counted;

static LIMIT: AtomicUsize = AtomicUsize::new(usize::MAX);
static HELD: AtomicUsize = AtomicUsize::new(0);

pub fn limit(mb: usize) {
    LIMIT.store(mb.saturating_mul(1 << 20), Ordering::SeqCst);
}

pub fn unlimited() {
    LIMIT.store(usize::MAX, Ordering::SeqCst);
}

/// Count this many bytes more, or end the program: little that is written in Rust asks whether
/// there is memory, and a refusal would end the rest of it with no answer and no reason.
fn count(bytes: usize) {
    let held = HELD.fetch_add(bytes, Ordering::Relaxed).saturating_add(bytes);
    if held > LIMIT.load(Ordering::Relaxed) {
        crate::out_of_memory();
    }
}

// SAFETY: each request goes to the system's allocator as it came, and so does what it gives back.
unsafe impl GlobalAlloc for Counted {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        count(layout.size());
        unsafe { System.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        count(layout.size());
        unsafe { System.alloc_zeroed(layout) }
    }

    unsafe fn realloc(&self, block: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        if size > layout.size() {
            count(size - layout.size());
        } else {
            HELD.fetch_sub(layout.size() - size, Ordering::Relaxed);
        }
        unsafe { System.realloc(block, layout, size) }
    }

    unsafe fn dealloc(&self, block: *mut u8, layout: Layout) {
        HELD.fetch_sub(layout.size(), Ordering::Relaxed);
        unsafe { System.dealloc(block, layout) }
    }
}

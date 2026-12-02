//! Thread-confined state behind thread-safe, non-agile COM identity objects.
//!
//! A COM wrapper may be released on another thread. It must never carry an Rc or
//! native apartment reference there. Registry entries keep state alive until their
//! last wrapper retires; only the owner thread can access or destroy that state.

use std::any::Any;
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::marker::PhantomData;
use std::mem::ManuallyDrop;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::rc::Rc;
use std::sync::{
    Arc, Weak,
    atomic::{AtomicU64, AtomicUsize, Ordering},
};
use windows::Win32::System::Threading::GetCurrentThreadId;

struct Entry {
    live: Weak<()>,
    value: Rc<dyn Any>,
    // Pin the DLL until apartment-owned native references have been released.
    _module: ModuleLease,
}

thread_local! {
    // Do not invoke foreign COM destructors from thread-detach/loader-lock TLS cleanup.
    // Valid apartment lifetimes drain explicitly; an abandoned owner is fail-closed
    // and remains pinned rather than destroying native state on a different thread.
    static ENTRIES: RefCell<ManuallyDrop<BTreeMap<u64, Entry>>> =
        const { RefCell::new(ManuallyDrop::new(BTreeMap::new())) };
}

static NEXT_ID: AtomicU64 = AtomicU64::new(1);
// Registry retention is not an additional COM object. Keep the existing object
// diagnostic exact while separately preventing unload during deferred destruction.
static RETAINED: AtomicUsize = AtomicUsize::new(0);

struct ModuleLease;

impl ModuleLease {
    fn new() -> Self {
        RETAINED.fetch_add(1, Ordering::AcqRel);
        Self
    }
}

impl Drop for ModuleLease {
    fn drop(&mut self) {
        RETAINED.fetch_sub(1, Ordering::AcqRel);
    }
}

pub(crate) fn retained() -> bool {
    RETAINED.load(Ordering::Acquire) != 0
}

fn thread_id() -> u32 {
    // SAFETY: GetCurrentThreadId has no memory preconditions.
    unsafe { GetCurrentThreadId() }
}

/// The COM object owns this token; only the originating thread can obtain its local state.
pub(crate) struct OwnerSlot<T: Any> {
    owner: u32,
    id: u64,
    live: Option<Arc<()>>,
    kind: PhantomData<fn() -> T>,
}

impl<T: Any> OwnerSlot<T> {
    pub(crate) fn new(value: Rc<T>) -> Self {
        drain_retired();
        let id = NEXT_ID
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |id| id.checked_add(1))
            .expect("apartment slot identity exhausted");
        let live = Arc::new(());
        ENTRIES.with(|entries| {
            let previous = entries.borrow_mut().insert(
                id,
                Entry {
                    live: Arc::downgrade(&live),
                    value,
                    _module: ModuleLease::new(),
                },
            );
            assert!(previous.is_none());
        });
        Self {
            owner: thread_id(),
            id,
            live: Some(live),
            kind: PhantomData,
        }
    }

    pub(crate) fn get(&self) -> Option<Rc<T>> {
        if thread_id() != self.owner {
            return None;
        }
        ENTRIES
            .try_with(|entries| {
                let entries = entries.try_borrow().ok()?;
                Rc::clone(&entries.get(&self.id)?.value).downcast().ok()
            })
            .ok()
            .flatten()
    }
}

impl<T: Any> Drop for OwnerSlot<T> {
    fn drop(&mut self) {
        drop(self.live.take());
        if thread_id() == self.owner {
            drain_retired();
        }
    }
}

/// Retire only this thread's expired identities, outside the registry borrow.
/// A foreign destructor can reenter COM and create or retire other slots.
pub(crate) fn drain_retired() {
    let retired = ENTRIES
        .try_with(|entries| {
            let Ok(mut entries) = entries.try_borrow_mut() else {
                return Vec::new();
            };
            let ids: Vec<_> = entries
                .iter()
                .filter(|(_, entry)| entry.live.strong_count() == 0)
                .map(|(&id, _)| id)
                .collect();
            let retired = ids
                .into_iter()
                .filter_map(|id| entries.remove(&id))
                .collect::<Vec<_>>();
            // BTreeMap may retain an allocated empty root. The TLS wrapper
            // deliberately has no destructor, so reclaim that allocation here
            // on the ordinary owner-thread path as well.
            if entries.is_empty() {
                **entries = BTreeMap::new();
            }
            retired
        })
        .unwrap_or_default();
    for entry in retired {
        let _ = catch_unwind(AssertUnwindSafe(|| drop(entry)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    struct Probe(Rc<Cell<u32>>);

    impl Drop for Probe {
        fn drop(&mut self) {
            self.0.set(self.0.get() + 1);
        }
    }

    #[test]
    fn ordinary_release_drops_local_state_once() {
        let drops = Rc::new(Cell::new(0));
        let slot = OwnerSlot::new(Rc::new(Probe(Rc::clone(&drops))));
        assert!(slot.get().is_some());
        assert_eq!(drops.get(), 0);
        drop(slot);
        assert_eq!(drops.get(), 1);
    }

    #[test]
    fn foreign_release_cannot_access_or_destroy_apartment_state() {
        let drops = Rc::new(Cell::new(0));
        let slot = OwnerSlot::new(Rc::new(Probe(Rc::clone(&drops))));
        std::thread::spawn(move || {
            assert!(slot.get().is_none());
            drop(slot);
        })
        .join()
        .unwrap();
        assert_eq!(drops.get(), 0);
        drain_retired();
        assert_eq!(drops.get(), 1);
        drain_retired();
        assert_eq!(drops.get(), 1);
    }

    #[test]
    fn abandoned_owner_never_destroys_state_or_unpins_module() {
        // Exercise the deliberate retention policy in a separate process, so the
        // permanent pin cannot contaminate other DLL lifetime tests.
        const CHILD: &str = "KEYRILL_ABANDONED_OWNER_TEST_CHILD";
        if std::env::var_os(CHILD).is_none() {
            let output = std::process::Command::new(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "apartment::tests::abandoned_owner_never_destroys_state_or_unpins_module",
                    "--nocapture",
                ])
                .env(CHILD, "1")
                .output()
                .unwrap();
            // The verification runner counts outer test receipts exactly.
            // Capture the nested harness output and require one executed test.
            let stdout = String::from_utf8_lossy(&output.stdout);
            assert!(
                output.status.success() && stdout.contains("1 passed; 0 failed"),
                "{stdout}\n{}",
                String::from_utf8_lossy(&output.stderr)
            );
            return;
        }

        use windows::Win32::Foundation::{S_FALSE, S_OK};

        struct CountDrop(Arc<AtomicUsize>);
        impl Drop for CountDrop {
            fn drop(&mut self) {
                self.0.fetch_add(1, Ordering::AcqRel);
            }
        }

        assert_eq!(crate::com::DllCanUnloadNow(), S_OK);
        let drops = Arc::new(AtomicUsize::new(0));
        let observed = Arc::clone(&drops);
        // The owner exits while a foreign thread still holds the identity.
        let slot = std::thread::spawn(move || OwnerSlot::new(Rc::new(CountDrop(observed))))
            .join()
            .unwrap();
        assert!(slot.get().is_none());
        assert_eq!(crate::com::DllCanUnloadNow(), S_FALSE);
        drop(slot);
        drain_retired();
        assert_eq!(drops.load(Ordering::Acquire), 0);
        assert_eq!(crate::com::DllCanUnloadNow(), S_FALSE);

        // A foreign last release before thread exit is likewise not permission
        // to run apartment destructors during TLS/loader-lock cleanup.
        let observed = Arc::clone(&drops);
        std::thread::spawn(move || {
            let slot = OwnerSlot::new(Rc::new(CountDrop(observed)));
            std::thread::spawn(move || drop(slot)).join().unwrap();
            // Deliberately omit the owner drain.
        })
        .join()
        .unwrap();
        drain_retired();
        assert_eq!(drops.load(Ordering::Acquire), 0);
        assert_eq!(RETAINED.load(Ordering::Acquire), 2);
        assert_eq!(crate::com::DllCanUnloadNow(), S_FALSE);
    }
}

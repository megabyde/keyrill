//! windows-rs requires Send + Sync even for non-agile COM implementations.
//! Only the token crosses the COM boundary. The creating thread owns the Rc.

use std::any::Any;
use std::cell::RefCell;
use std::marker::PhantomData;
use std::mem::ManuallyDrop;
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

struct Entry {
    value: Rc<dyn Any>,
    token: Arc<Token>,
}

// A TLS destructor could call COM under the loader lock. Release entries explicitly.
// If the host exits the owner thread with outstanding references, the abandoned
// entries keep the DLL loaded until process exit.
type Entries = RefCell<ManuallyDrop<Vec<Entry>>>;
thread_local! {
    static VALUES: Entries = const { RefCell::new(ManuallyDrop::new(Vec::new())) };
}

// Both the COM wrapper and the apartment entry must be gone before the DLL can unload
static LIVE: AtomicUsize = AtomicUsize::new(0);

struct Token;

impl Drop for Token {
    fn drop(&mut self) {
        LIVE.fetch_sub(1, Ordering::AcqRel);
    }
}

pub(crate) struct Apartment<T> {
    token: Arc<Token>,
    marker: PhantomData<fn() -> T>,
}

impl<T: 'static> Apartment<T> {
    pub(crate) fn new(value: Rc<T>) -> Self {
        retire(None);
        let token = Arc::new(Token);
        LIVE.fetch_add(1, Ordering::AcqRel);
        VALUES.with_borrow_mut(|values| {
            values.push(Entry {
                value,
                token: Arc::clone(&token),
            });
        });
        Self {
            token,
            marker: PhantomData,
        }
    }

    pub(crate) fn get(&self) -> Option<Rc<T>> {
        // The token stays unique even if the OS reuses a thread ID.
        // Clone before the callback, which may reenter or release another object.
        VALUES.with_borrow(|values| {
            let entry = values
                .iter()
                .find(|entry| Arc::ptr_eq(&entry.token, &self.token))?;
            Rc::clone(&entry.value).downcast().ok()
        })
    }
}

impl<T> Drop for Apartment<T> {
    fn drop(&mut self) {
        retire(Some(&self.token));
    }
}

// If the final Release runs on a foreign thread, the owner collects the entry
// on its next allocation or release. A foreign thread can only drop its token.
fn retire(mut token: Option<&Arc<Token>>) {
    while let Some(entry) = VALUES.with_borrow_mut(|values| {
        let index = values.iter().position(|entry| match token {
            Some(token) => Arc::ptr_eq(token, &entry.token),
            None => Arc::strong_count(&entry.token) == 1,
        })?;
        let entry = values.swap_remove(index);
        if values.is_empty() {
            **values = Vec::new();
        }
        Some(entry)
    }) {
        // Releasing an interface can call back into the registry
        drop(entry);
        token = None;
    }
}

pub(crate) fn idle() -> bool {
    LIVE.load(Ordering::Acquire) == 0
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;
    use std::thread;

    #[test]
    fn foreign_thread_cannot_access_or_destroy_the_value() {
        let value = Rc::new(Cell::new(1));
        let handle = Apartment::new(Rc::clone(&value));
        handle.get().unwrap().set(2);
        thread::spawn(move || {
            let other = Apartment::new(Rc::new(Cell::new(3)));
            assert!(handle.get().is_none());
            assert_eq!(other.get().unwrap().get(), 3);
            drop(other);
            drop(handle);
            assert!(!idle());
        })
        .join()
        .unwrap();
        assert_eq!(value.get(), 2);
        assert_eq!(Rc::strong_count(&value), 2);
        assert!(!idle());
        assert_eq!(Rc::strong_count(&value), 2);
        drop(Apartment::new(Rc::new(())));
        assert_eq!(Rc::strong_count(&value), 1);
    }

    #[test]
    fn final_release_can_reenter_on_the_owner_thread() {
        struct Outer(Apartment<Cell<u32>>);
        impl Drop for Outer {
            fn drop(&mut self) {
                self.0.get().unwrap().set(4);
            }
        }
        let value = Rc::new(Cell::new(0));
        let inner = Apartment::new(Rc::clone(&value));
        drop(Apartment::new(Rc::new(Outer(inner))));
        assert_eq!(value.get(), 4);
        assert_eq!(Rc::strong_count(&value), 1);
        VALUES.with_borrow(|values| assert_eq!(values.capacity(), 0));
    }

    #[test]
    fn stale_token_cannot_resolve_after_owner_teardown() {
        assert!(!std::mem::needs_drop::<Entries>());
        let stale = thread::spawn(|| Apartment::new(Rc::new(Cell::new(1))))
            .join()
            .unwrap();
        let current = Apartment::new(Rc::new(Cell::new(2)));
        assert!(stale.get().is_none());
        assert_eq!(current.get().unwrap().get(), 2);
        let token = Arc::downgrade(&stale.token);
        drop(stale);
        drop(current);
        assert_eq!(token.strong_count(), 1);
        assert!(!idle());
    }
}

use std::marker::PhantomData;
use windows::{
    core::Result,
    Win32::System::Com::{
        CoInitializeEx, CoUninitialize, COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE,
    },
};

/// Balances successful STA initialization on its originating thread.
#[must_use = "keep the apartment alive for the complete native operation"]
pub(crate) struct StaApartment(PhantomData<*mut ()>);

impl StaApartment {
    pub(crate) fn new() -> Result<Self> {
        // SAFETY: COM records initialization on this thread. Both S_OK and S_FALSE
        // require a matching CoUninitialize; failures construct no guard.
        unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE) }.ok()?;
        Ok(Self(PhantomData))
    }
}

impl Drop for StaApartment {
    fn drop(&mut self) {
        // SAFETY: PhantomData<*mut ()> prevents sending or sharing this guard.
        unsafe { CoUninitialize() };
    }
}

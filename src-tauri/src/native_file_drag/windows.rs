use super::NativeDragEndPayload;
use anyhow::{anyhow, Context, Result};
use std::ffi::OsStr;
use std::os::windows::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use tauri::{Emitter, Runtime, WebviewWindow};
use windows::core::{implement, BOOL, HRESULT, PCWSTR};
use windows::Win32::Foundation::{
    DRAGDROP_S_CANCEL, DRAGDROP_S_DROP, DRAGDROP_S_USEDEFAULTCURSORS, S_OK,
};
use windows::Win32::System::Com::{IBindCtx, IDataObject};
use windows::Win32::System::Ole::{
    DoDragDrop, IDropSource, IDropSource_Impl, OleInitialize, OleUninitialize, DROPEFFECT,
    DROPEFFECT_COPY, DROPEFFECT_LINK, DROPEFFECT_NONE,
};
use windows::Win32::System::SystemServices::{MK_LBUTTON, MK_RBUTTON, MODIFIERKEYS_FLAGS};
use windows::Win32::UI::Shell::Common::ITEMIDLIST;
use windows::Win32::UI::Shell::{
    BHID_DataObject, ILCreateFromPathW, ILFree, SHCreateShellItemArrayFromIDLists,
    SHParseDisplayName,
};

struct OleGuard;

impl OleGuard {
    fn new() -> Result<Self> {
        unsafe { OleInitialize(None) }.context("OleInitialize 失败")?;
        Ok(Self)
    }
}

impl Drop for OleGuard {
    fn drop(&mut self) {
        unsafe { OleUninitialize() };
    }
}

struct PidlList(Vec<*const ITEMIDLIST>);

impl Drop for PidlList {
    fn drop(&mut self) {
        for pidl in self.0.drain(..) {
            unsafe { ILFree(Some(pidl)) };
        }
    }
}

#[implement(IDropSource)]
struct AexusDropSource;

impl IDropSource_Impl for AexusDropSource_Impl {
    fn QueryContinueDrag(
        &self,
        fescapepressed: BOOL,
        grfkeystate: MODIFIERKEYS_FLAGS,
    ) -> HRESULT {
        if fescapepressed.as_bool() {
            DRAGDROP_S_CANCEL
        } else if (grfkeystate.0 & (MK_LBUTTON.0 | MK_RBUTTON.0)) == 0 {
            DRAGDROP_S_DROP
        } else {
            S_OK
        }
    }

    fn GiveFeedback(&self, _dweffect: DROPEFFECT) -> HRESULT {
        DRAGDROP_S_USEDEFAULTCURSORS
    }
}

fn strip_verbatim_prefix(path: &Path) -> String {
    aexus_core::portable_path::strip_windows_verbatim(path)
        .to_string_lossy()
        .into_owned()
}

fn extended_windows_path(clean: &str) -> String {
    if clean.starts_with(r"\\?\") {
        clean.to_owned()
    } else if let Some(unc) = clean.strip_prefix(r"\\") {
        format!(r"\\?\UNC\{unc}")
    } else {
        format!(r"\\?\{clean}")
    }
}

fn resolve_pidl(path: &Path) -> Result<*const ITEMIDLIST> {
    let clean = strip_verbatim_prefix(path);
    let wide: Vec<u16> = OsStr::new(&clean)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    if wide.len() <= 260 {
        let pidl = unsafe { ILCreateFromPathW(PCWSTR(wide.as_ptr())) };
        if !pidl.is_null() {
            return Ok(pidl as *const ITEMIDLIST);
        }
    }
    for candidate in [clean.as_str(), extended_windows_path(&clean).as_str()] {
        let wide_candidate: Vec<u16> = OsStr::new(candidate)
            .encode_wide()
            .chain(std::iter::once(0))
            .collect();
        let mut pidl: *mut ITEMIDLIST = std::ptr::null_mut();
        if unsafe {
            SHParseDisplayName(
                PCWSTR(wide_candidate.as_ptr()),
                None::<&IBindCtx>,
                &mut pidl,
                0,
                None,
            )
        }
        .is_ok()
            && !pidl.is_null()
        {
            return Ok(pidl as *const ITEMIDLIST);
        }
    }
    Err(anyhow!("无法解析拖出文件路径：{clean}"))
}

pub(super) fn start_drag<R: Runtime>(window: &WebviewWindow<R>, paths: &[PathBuf]) -> Result<()> {
    let paths = paths.to_vec();
    let emit_window = window.clone();
    let (init_tx, init_rx) = mpsc::channel::<Result<()>>();

    window
        .run_on_main_thread(move || {
            let prepared = (|| -> Result<(OleGuard, IDataObject, IDropSource)> {
                let ole = OleGuard::new()?;
                let mut pidls = PidlList(Vec::with_capacity(paths.len()));
                for path in &paths {
                    pidls.0.push(resolve_pidl(path)?);
                }
                let array = unsafe { SHCreateShellItemArrayFromIDLists(&pidls.0) }
                    .context("无法构造 Shell 文件列表")?;
                let data_object: IDataObject =
                    unsafe { array.BindToHandler(None, &BHID_DataObject) }
                        .context("无法绑定 Shell IDataObject")?;
                let drop_source: IDropSource = AexusDropSource.into();
                Ok((ole, data_object, drop_source))
            })();

            let (_ole, data_object, drop_source) = match prepared {
                Ok(ready) => {
                    let _ = init_tx.send(Ok(()));
                    ready
                }
                Err(err) => {
                    let _ = init_tx.send(Err(err));
                    return;
                }
            };

            let mut effect = DROPEFFECT_NONE;
            let hr = unsafe {
                DoDragDrop(
                    &data_object,
                    &drop_source,
                    DROPEFFECT_COPY | DROPEFFECT_LINK,
                    &mut effect,
                )
            };
            let op_name = if (effect.0 & DROPEFFECT_COPY.0) != 0 {
                "copy"
            } else if (effect.0 & DROPEFFECT_LINK.0) != 0 {
                "link"
            } else if hr == DRAGDROP_S_DROP {
                "drop"
            } else {
                "none"
            };

            let _ = emit_window.emit(
                "aexus://native-drag-end",
                NativeDragEndPayload {
                    operation: op_name.to_owned(),
                },
            );
        })
        .context("无法在 Windows UI 线程启动系统拖拽")?;

    init_rx
        .recv()
        .map_err(|_| anyhow!("Windows 拖拽初始化通道异常关闭"))?
}

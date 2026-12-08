use anyhow::Result;
use std::io::Write;

pub(super) fn copy(format: &str, bytes: &[u8]) -> Result<()> {
    let mut data = tempfile::NamedTempFile::new()?;
    data.write_all(bytes)?;
    data.flush()?;
    #[cfg(target_os="macos")]
    let status=std::process::Command::new("/usr/bin/osascript").args(["-l","JavaScript","-e",r#"
ObjC.import('AppKit');
function run(a) {
 const d=$.NSData.dataWithContentsOfFile($(a[0])), item=$.NSPasteboardItem.alloc.init;
 if(a[1]==='png'){
   if(!item.setDataForType(d,$('public.png')))throw Error('PNG clipboard unavailable');
   const image=$.NSImage.alloc.initWithData(d);
   if(image.TIFFRepresentation) item.setDataForType(image.TIFFRepresentation,$('public.tiff'));
 }else{
   const string=$.NSString.alloc.initWithDataEncoding(d,$.NSUTF8StringEncoding);
   if(!item.setStringForType(string,$('public.utf8-plain-text')))throw Error('text clipboard unavailable');
   if(a[1]==='svg') item.setDataForType(d,$('public.svg-image'));
 }
 const pb=$.NSPasteboard.generalPasteboard;pb.clearContents;
 if(!pb.writeObjects($.NSArray.arrayWithObject(item)))throw Error('pasteboard write failed');
}"#]).arg(data.path()).arg(format).status()?;
    #[cfg(windows)]
    let status = {
        use std::os::windows::process::CommandExt;
        std::process::Command::new("powershell.exe").creation_flags(0x08000000).args(["-NoProfile","-NonInteractive","-STA","-Command",r#"
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$b=[IO.File]::ReadAllBytes($env:AEXUS_CLIPBOARD_INPUT)
$d=New-Object Windows.Forms.DataObject
if($env:AEXUS_CLIPBOARD_FORMAT -eq 'png') {
 $s=[IO.MemoryStream]::new($b)
 $img=[Drawing.Bitmap]::new($s)
 $d.SetImage($img)
 $d.SetData('PNG',$false,[IO.MemoryStream]::new($b))
} else {
 $d.SetText([Text.Encoding]::UTF8.GetString($b),[Windows.Forms.TextDataFormat]::UnicodeText)
 if($env:AEXUS_CLIPBOARD_FORMAT -eq 'svg'){$d.SetData('image/svg+xml',$false,[IO.MemoryStream]::new($b))}
}
[Windows.Forms.Clipboard]::SetDataObject($d,$true,5,100)
"#]).env("AEXUS_CLIPBOARD_INPUT",data.path()).env("AEXUS_CLIPBOARD_FORMAT",format).status()?
    };
    #[cfg(any(target_os = "macos", windows))]
    {
        anyhow::ensure!(status.success(), "system clipboard rejected rendered data");
        Ok(())
    }
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        let _ = format;
        anyhow::bail!("native clipboard requires macOS or Windows")
    }
}

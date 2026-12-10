use crate::models::MediaDocumentInfo;
use anyhow::{bail, ensure, Context, Result};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

pub(super) fn inspect(path: &Path, ext: &str) -> Result<Option<MediaDocumentInfo>> {
    let mut file = File::open(path)?;
    let (duration_ms, video, mime) = match ext {
        "wav" => (wave_duration(&mut file)?, false, "audio/wav"),
        "aif" | "aiff" => (aiff_duration(&mut file)?, false, "audio/aiff"),
        "mp3" => (mp3_duration(&mut file)?, false, "audio/mpeg"),
        "mp4" | "m4a" | "mov" | "m4v" => {
            let size = file.metadata()?.len();
            let mut mv = Movie::default();
            movie_atoms(&mut file, 0, size, &mut mv, 0)?;
            let ms = mv.duration.context("missing movie duration")?;
            (
                ms,
                mv.video,
                if ext == "mov" {
                    "video/quicktime"
                } else if mv.video {
                    "video/mp4"
                } else {
                    "audio/mp4"
                },
            )
        }
        "ogg" => (ogg_duration(&mut file)?, false, "audio/ogg"),
        "webm" => {
            let end = file.metadata()?.len();
            let mut info = Webm::default();
            ebml(&mut file, end, 0, &mut info)?;
            let ms = info.duration.context("WebM duration is unavailable")?
                * info.scale.unwrap_or(1_000_000) as f64
                / 1_000_000.0;
            ensure!(ms.is_finite() && ms >= 0.0, "invalid WebM duration");
            (
                ms.round() as i64,
                info.video,
                if info.video {
                    "video/webm"
                } else {
                    "audio/webm"
                },
            )
        }
        _ => bail!("unsupported media format {ext}"),
    };
    Ok(Some(MediaDocumentInfo {
        duration_ms,
        has_video: video,
        mime_type: Some(mime.into()),
    }))
}

fn read<const N: usize>(f: &mut File) -> Result<[u8; N]> {
    let mut buf = [0; N];
    f.read_exact(&mut buf)?;
    Ok(buf)
}

fn aiff_duration(f: &mut File) -> Result<i64> {
    ensure!(&read::<4>(f)? == b"FORM", "invalid AIFF container");
    let declared = u64::from(u32::from_be_bytes(read(f)?)) + 8;
    let format = read::<4>(f)?;
    ensure!(
        &format == b"AIFF" || &format == b"AIFC",
        "invalid AIFF format"
    );
    let limit = f.metadata()?.len();
    ensure!(declared <= limit && declared >= 12, "truncated AIFF");
    while f.stream_position()?.saturating_add(8) <= declared {
        let kind = read::<4>(f)?;
        let size = u64::from(u32::from_be_bytes(read(f)?));
        let start = f.stream_position()?;
        let end = start.checked_add(size).context("AIFF chunk overflow")?;
        ensure!(end <= declared, "truncated AIFF chunk");
        if &kind == b"COMM" {
            ensure!(size >= 18, "truncated AIFF stream description");
            let channels = u16::from_be_bytes(read(f)?);
            let frames = u32::from_be_bytes(read(f)?);
            let bits = u16::from_be_bytes(read(f)?);
            let raw = read::<10>(f)?;
            let exponent = u16::from_be_bytes([raw[0], raw[1]]);
            ensure!(
                channels > 0 && bits > 0 && (1..0x7fff).contains(&exponent),
                "invalid AIFF audio description"
            );
            let mantissa = u64::from_be_bytes(raw[2..].try_into()?);
            let rate = (mantissa as f64) * 2_f64.powi(i32::from(exponent) - 16383 - 63);
            ensure!(rate.is_finite() && rate > 0., "invalid AIFF sampling rate");
            return Ok((f64::from(frames) * 1000. / rate).round() as i64);
        }
        f.seek(SeekFrom::Start(end + (size & 1)))?;
    }
    bail!("AIFF has no common audio descriptor")
}

fn wave_duration(f: &mut File) -> Result<i64> {
    let header = read::<12>(f)?;
    ensure!(
        &header[..4] == b"RIFF" && &header[8..] == b"WAVE",
        "invalid WAV header"
    );
    let end = f.metadata()?.len();
    let mut rate = 0;
    let mut payload = 0;
    while f.stream_position()? + 8 <= end {
        let tag = read::<4>(f)?;
        let len = u64::from(u32::from_le_bytes(read(f)?));
        let start = f.stream_position()?;
        ensure!(len <= end - start, "truncated WAV chunk");
        if &tag == b"fmt " && len >= 16 {
            f.seek(SeekFrom::Start(start + 8))?;
            rate = u32::from_le_bytes(read(f)?);
        }
        if &tag == b"data" {
            payload += len;
        }
        f.seek(SeekFrom::Start(start + len + len % 2))?;
    }
    ensure!(
        rate > 0 && payload > 0,
        "WAV format or audio data is missing"
    );
    Ok(((payload as f64 * 1000.) / f64::from(rate)).round() as i64)
}

#[derive(Default)]
struct Movie {
    duration: Option<i64>,
    video: bool,
}

fn movie_atoms(f: &mut File, start: u64, end: u64, mv: &mut Movie, depth: u8) -> Result<()> {
    ensure!(depth < 8, "invalid movie nesting");
    let mut pos = start;
    while end - pos >= 8 {
        f.seek(SeekFrom::Start(pos))?;
        let size = u32::from_be_bytes(read(f)?);
        let typ = read::<4>(f)?;
        let size = match size {
            0 => end - pos,
            1 => u64::from_be_bytes(read(f)?),
            n => u64::from(n),
        };
        let data = f.stream_position()?;
        ensure!(
            size >= data - pos && size <= end - pos,
            "invalid movie atom size"
        );
        let limit = pos + size;
        match &typ {
            b"moov" | b"trak" | b"mdia" => movie_atoms(f, data, limit, mv, depth + 1)?,
            b"mvhd" => {
                let version = read::<4>(f)?[0];
                ensure!(version <= 1, "invalid movie header version");
                let offset = if version == 1 { 20 } else { 12 };
                ensure!(
                    limit - data >= offset + if version == 1 { 12 } else { 8 },
                    "truncated movie header"
                );
                f.seek(SeekFrom::Start(data + offset))?;
                let scale = u32::from_be_bytes(read(f)?);
                let duration = if version == 1 {
                    u64::from_be_bytes(read(f)?)
                } else {
                    u64::from(u32::from_be_bytes(read(f)?))
                };
                ensure!(
                    scale > 0
                        && duration != u64::MAX
                        && !(version == 0 && duration == u64::from(u32::MAX)),
                    "unknown movie duration"
                );
                mv.duration = Some((duration as f64 * 1000.0 / f64::from(scale)).round() as i64);
            }
            b"hdlr" if limit - data >= 12 => {
                f.seek(SeekFrom::Start(data + 8))?;
                if &read::<4>(f)? == b"vide" {
                    mv.video = true;
                }
            }
            _ => {}
        }
        pos = limit;
    }
    Ok(())
}

// MPEG Layer III duration from actual frames, including variable bitrate streams.
fn mp3_duration(f: &mut File) -> Result<i64> {
    let end = f.metadata()?.len();
    let mut pos = 0;
    if end >= 10 {
        let h = read::<10>(f)?;
        if &h[..3] == b"ID3" {
            pos = 10
                + h[6..10]
                    .iter()
                    .fold(0u64, |acc, b| acc * 128 + u64::from(*b & 0x7f));
            if h[3] == 4 && h[5] & 0x10 != 0 {
                pos += 10;
            }
        }
    }
    let mut secs = 0.0;
    let search_limit = pos.saturating_add(1024 * 1024);
    while pos + 4 <= end {
        f.seek(SeekFrom::Start(pos))?;
        let h = read::<4>(f)?;
        let ver = (h[1] >> 3) & 3;
        let layer = (h[1] >> 1) & 3;
        let bi = usize::from(h[2] >> 4);
        let ri = usize::from((h[2] >> 2) & 3);
        if h[0] != 0xff
            || h[1] & 0xe0 != 0xe0
            || ver == 1
            || layer != 1
            || bi == 0
            || bi == 15
            || ri == 3
        {
            if secs > 0.0 || pos > search_limit {
                break;
            }
            pos += 1;
            continue;
        }
        let kbps = if ver == 3 {
            [
                0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320,
            ][bi]
        } else {
            [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160][bi]
        };
        let freq = [44100u32, 48000, 32000][ri]
            / if ver == 3 {
                1
            } else if ver == 2 {
                2
            } else {
                4
            };
        let samples = if ver == 3 { 1152u32 } else { 576 };
        let len = (samples / 8 * kbps * 1000) / freq + u32::from((h[2] >> 1) & 1);
        if u64::from(len) > end - pos {
            break;
        }
        secs += f64::from(samples) / f64::from(freq);
        pos += u64::from(len);
    }
    ensure!(secs > 0., "missing MP3 audio frames");
    Ok((secs * 1000.).round() as i64)
}

fn ogg_duration(f: &mut File) -> Result<i64> {
    let end = f.metadata()?.len();
    let mut rate = 0;
    let mut serial = None;
    let mut granule = 0;
    let mut pre_skip = 0;
    while f.stream_position()? + 27 <= end {
        let header = read::<27>(f)?;
        ensure!(
            &header[..4] == b"OggS" && header[4] == 0,
            "invalid Ogg page"
        );
        let id = u32::from_le_bytes(header[14..18].try_into()?);
        let mut lacing = vec![0; header[26] as usize];
        f.read_exact(&mut lacing)?;
        let start = f.stream_position()?;
        let len: u64 = lacing.iter().map(|v| u64::from(*v)).sum();
        ensure!(len <= end - start, "truncated Ogg page");
        if serial.is_none() && len >= 19 {
            let h = read::<19>(f)?;
            if &h[..8] == b"OpusHead" {
                rate = 48000;
                pre_skip = u64::from(u16::from_le_bytes(h[10..12].try_into()?));
                serial = Some(id);
            } else if &h[..7] == b"\x01vorbis" {
                rate = u32::from_le_bytes(h[12..16].try_into()?);
                serial = Some(id);
            }
        }
        if serial == Some(id) {
            let v = u64::from_le_bytes(header[6..14].try_into()?);
            if v != u64::MAX {
                granule = granule.max(v);
            }
        }
        f.seek(SeekFrom::Start(start + len))?;
    }
    ensure!(rate > 0, "unknown Ogg audio stream");
    Ok((granule.saturating_sub(pre_skip) as f64 * 1000. / f64::from(rate)).round() as i64)
}

#[derive(Default)]
struct Webm {
    duration: Option<f64>,
    scale: Option<u64>,
    video: bool,
}

fn vint(f: &mut File, id: bool) -> Result<(u64, bool)> {
    let byte = read::<1>(f)?[0];
    let n = byte.leading_zeros() + 1;
    ensure!(n <= if id { 4 } else { 8 }, "invalid EBML integer");
    let mut val = u64::from(if id { byte } else { byte & !(1 << (8 - n)) });
    for _ in 1..n {
        val = (val << 8) + u64::from(read::<1>(f)?[0]);
    }
    Ok((val, !id && val == (1u64 << (7 * n)) - 1))
}

fn ebml(f: &mut File, end: u64, depth: u8, out: &mut Webm) -> Result<()> {
    ensure!(depth < 7, "excessive EBML nesting");
    while f.stream_position()? < end {
        let (id, _) = vint(f, true)?;
        let (len, unknown) = vint(f, false)?;
        let data = f.stream_position()?;
        ensure!(
            data <= end && (unknown || len <= end - data),
            "invalid EBML element length"
        );
        let limit = if unknown { end } else { data + len };
        match id {
            0x18538067 | 0x1549a966 | 0x1654ae6b | 0xae => ebml(f, limit, depth + 1, out)?,
            0x4489 if len == 4 => out.duration = Some(f64::from(f32::from_be_bytes(read(f)?))),
            0x4489 if len == 8 => out.duration = Some(f64::from_be_bytes(read(f)?)),
            0x2ad7b1 | 0x83 if len <= 8 => {
                let mut value = 0;
                for _ in 0..len {
                    value = (value << 8) | u64::from(read::<1>(f)?[0]);
                }
                if id == 0x83 {
                    out.video |= value == 1;
                } else {
                    out.scale = Some(value);
                }
            }
            _ => {}
        }
        f.seek(SeekFrom::Start(limit))?;
    }
    Ok(())
}

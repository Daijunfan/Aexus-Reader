# FFmpeg MOV helper for Windows

`ffmpeg-mov.exe` is a standalone FFmpeg 8.1.4 executable for Windows x64. It copies the H.264 and AAC streams produced by Windows Media Transcoder into a QuickTime MOV file. Its build enables the MOV/MP4 demuxer, the MOV muxer and the local file protocol. The executable has no encoders, decoders or network support. FFmpeg is licensed under the GNU Lesser General Public License version 2.1 or later. [License text](LICENSE-LGPL-2.1.txt) · [FFmpeg legal information](https://ffmpeg.org/legal.html)

The corresponding FFmpeg source is the unchanged upstream release below. The build uses Zig 0.15.2 for arm64 macOS. The compiler wrapper removes a workaround for GNU ld that Zig’s linker does not accept. The verified executable retains the Windows ASLR, high-entropy address space and NX flags.

| File | SHA-256 |
| --- | --- |
| [`ffmpeg-8.1.4.tar.xz`](https://ffmpeg.org/releases/ffmpeg-8.1.4.tar.xz) | `8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac` |
| [`zig-aarch64-macos-0.15.2.tar.xz`](https://ziglang.org/download/0.15.2/zig-aarch64-macos-0.15.2.tar.xz) | `3cc2bab367e185cdfb27501c4b30b1b0653c28d9f73df8dc91488e66ece5fa6b` |
| `ffmpeg-mov.exe` | `b1bba1754bb626cbfe3ccae1c8b25bf4284f30a6b1d3b7f7ec51aabe994485f9` |

The FFmpeg archive signature was verified against the upstream release key `FCF986EA15E6E293A5644F10B4322F04D67658D8`. The build script verifies both archive checksums and the FFmpeg signature before extraction. [Signature](https://ffmpeg.org/releases/ffmpeg-8.1.4.tar.xz.asc) · [Release verification](https://ffmpeg.org/download.html#releases) · [Zig release index](https://ziglang.org/download/index.json)

Run this from the current directory on arm64 macOS with Python 3.11 or newer, Xcode command-line tools, Make and GnuPG. The script uses a scratch directory and does not install the compiler or the helper.

```sh
python3 rebuild.py /private/tmp/aexus-ffmpeg-mov.ggPjhr
```

The executable is written to `windows-cli/ffmpeg.exe` inside the scratch directory. FFmpeg embeds its configure arguments, including the original scratch path shown above. A different scratch path can change the executable checksum.

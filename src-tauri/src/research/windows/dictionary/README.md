# Windows offline dictionary data

The embedded index combines English-to-Chinese WikDict entries with CC-CEDICT
entries for simplified and traditional Chinese. Its coverage differs from the
system dictionaries installed by macOS. Lookup is local to the application.

- [WikDict English–Chinese](https://download.wikdict.com/dictionaries/stardict/wikdict-en-zh.zip), published by Karl Bartel on 2026-11-26. The publisher's StarDict export credits [WikDict](https://www.wikdict.com/page/download), [DBnary](https://kaiko.getalp.org/about-dbnary/), [Wiktionary contributors](https://www.wiktionary.org/), and [FreeDict](https://freedict.org/). SHA-256 `cd8cf58f136298b2414beec5e098af4380da7f77bce71ffa58496ec1571ba25e`.
- [CC-CEDICT](https://www.mdbg.net/chinese/dictionary?page=cc-cedict), maintained by the CC-CEDICT community and published by MDBG on 2026-12-09. It builds on CEDICT by Paul Andrew Denisowski (1997–1998). SHA-256 `9d0a4298c2fb70f2a6b2dcbfa5f9389628be79c42282f9e8511fc4201577b477`.

Both sources and this derived data are licensed under
[Creative Commons Attribution-ShareAlike 4.0 International](https://creativecommons.org/licenses/by-sa/4.0/).
The generator converts StarDict markup to plain text, normalizes lookup keys,
indexes both Chinese spellings, and deduplicates matching definitions.

```sh
python3 generate.py wikdict-en-zh.zip cedict_1_0_ts_utf-8_mdbg.txt.gz terms.tsv.gz
```

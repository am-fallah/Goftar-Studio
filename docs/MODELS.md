# Speech packs

The interface is available in English and Persian. Recognition languages are selected separately. The two editions use the same pinned [TinyASR](https://github.com/dkaraush/tinyasr) catalog of **38 packs** with **94 unique language, dialect and writing-system codes**. A language can appear in more than one pack. Automatic detection depends on the installed packs and the speech sample.

## Getting ready for offline use

1. Start with `fa` for Persian v2 or `en-ru-uk` for English, Russian and Ukrainian. The Mac app provisions both on first launch. The web build includes local copies that the browser can install.
2. Open **Models** to add another pack. The official source is [TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR). You can also import a supported `.tzf` or `.tzf.gz` file. The web edition accepts a configured mirror and has an offline/local mode.
3. Check that the pack is installed and transcribe a short sample. On the web, also try a video that needs the fallback decoder. Keep the same browser profile and origin.
4. Choose **Check for updates** when online. The apps check compatibility before activating an update. If a previous working copy was retained, use rollback to restore it.

Downloaded models occupy local storage. Browser storage can be evicted. The [Web model store](../web/src/lib/models/store.ts) and [Mac model store](../macos/native/Sources/GoftarKit/ModelStore.swift) are independent. Changing a speech pack does not translate saved projects.

## Catalog

Sizes are compressed decimal megabytes from the [pinned metadata](../web/upstream/probe.json), rounded to one decimal place. The build downloads the two default packs and three helpers for speech activity detection, language identification and paragraphing. The remaining packs are optional.

| Pack | Languages and variants | MB |
| --- | --- | ---: |
| `en-ru-uk` | English, Russian, Ukrainian (default) | 33.4 |
| `fa` | Persian (default) | 35.8 |
| `en-fa` | English, Persian (bilingual) | 30.1 |
| `en-es-it-pt` | English, Spanish, Italian, Portuguese | 32.2 |
| `uz` | Uzbek, English | 34.2 |
| `en-km` | English, Khmer | 30.1 |
| `ar` | Arabic (standard + 11 dialects) | 31.3 |
| `id-ms` | Indonesian, Malay | 31.3 |
| `fr-de` | French, German | 32.3 |
| `zh` | Chinese (Simplified, Traditional) | 37.2 |
| `tr-az` | Turkish, Azerbaijani | 31.3 |
| `hi-mr-ur` | Hindi, Marathi, Urdu | 31.8 |
| `pl-cs-sk` | Polish, Czech, Slovak | 31.8 |
| `bg-sr-hr-bs-sl-mk` | Bulgarian, Serbian, Croatian, Bosnian, Slovenian, Macedonian | 36.8 |
| `ko` | Korean | 37.8 |
| `vi` | Vietnamese | 36.8 |
| `nl-sv-no-da-is-af` | Dutch, Swedish, Norwegian, Danish, Icelandic, Afrikaans | 38.3 |
| `ja` | Japanese (Standard, Hiragana, Katakana) | 38.8 |
| `he` | Hebrew | 37.8 |
| `kk-ky` | Kazakh, Kyrgyz | 37.8 |
| `th-lo` | Thai, Lao | 36.8 |
| `my` | Burmese | 35.8 |
| `gu-bn-pa-si-or-as` | Gujarati, Bengali, Punjabi, Sinhala, Odia, Assamese | 38.3 |
| `ta-te-kn-ml` | Tamil, Telugu, Kannada, Malayalam | 38.7 |
| `hu-fi-et` | Hungarian, Finnish, Estonian | 37.8 |
| `ro-sq` | Romanian, Albanian | 36.8 |
| `el` | Greek | 35.8 |
| `ka-hy` | Georgian, Armenian | 36.8 |
| `yue` | Cantonese | 39.7 |
| `lt-lv` | Lithuanian, Latvian | 36.8 |
| `ku` | Kurdish (Kurmanji, Sorani) | 36.8 |
| `tt-ba` | Tatar, Bashkir | 37.8 |
| `mn` | Mongolian | 36.7 |
| `tg` | Tajik | 36.7 |
| `tk` | Turkmen | 36.8 |
| `am` | Amharic | 36.7 |
| `be` | Belarusian | 36.8 |
| `bn` | Bengali | 35.8 |

The [Web catalog generator](../web/scripts/generate-catalog.mjs) checks the source metadata against the engine probe. The [native catalog](../macos/native/Sources/GoftarKit/Resources/catalog.json) also records compressed identities. The pinned Persian gzip wrapper can differ from the model host’s wrapper. The decoded weights have the same digest.

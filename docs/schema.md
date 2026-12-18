# Content database schema, version 1

The app opens `Content/content.sqlite` read-only. An item is identified by its kind (`character` or `word`) and simplified spelling. Store that pair in progress, bookmarks, and other persistent records. Integer row IDs are local to a build and serve only to join its tables.

SQLite stores Boolean flags as integers. Ranks and character batches start at 1. Positions start at 0 within their parent or group. Use an explicit `ORDER BY` when reading ranked or positioned rows.

## `character`

| Column | Type | Meaning |
| --- | --- | --- |
| `id` | `INTEGER PRIMARY KEY` | Local character row ID. |
| `char` | `TEXT UNIQUE` | One simplified Han character. |
| `rank` | `INTEGER UNIQUE` | Contiguous character rank. |
| `batch` | `INTEGER` | One-based group of 20, computed as `(rank - 1) / 20 + 1` with integer division. |

## `word`

| Column | Type | Meaning |
| --- | --- | --- |
| `id` | `INTEGER PRIMARY KEY` | Local word row ID. |
| `word` | `TEXT UNIQUE` | Simplified spelling. |
| `rank` | `INTEGER UNIQUE` | Contiguous word rank, including single-character words. |
| `is_card` | `INTEGER` | `1` for multi-character word cards and `0` for single-character words that use the matching `character` card. |
| `has_translations` | `INTEGER` | `1` when the word has both French and Spanish glosses. Defaults to `0` in the base database. |
| `category` | Nullable `TEXT` | Foreign key to `category.id`. The base database leaves it NULL. |

## `word_char`

The primary key is `(word_id, position)`. There is one row per character occurrence, including repetitions, in every ranked word.

| Column | Type | Meaning |
| --- | --- | --- |
| `word_id` | `INTEGER` | Foreign key to `word.id`. |
| `position` | `INTEGER` | Character offset in the simplified spelling. |
| `character_id` | Nullable `INTEGER` | Foreign key to `character.id`. NULL means the character is outside the character deck and does not lock the word. |

## `pronunciation`

The primary key is `(item_kind, item_id, variety, position)`. The kind determines which table contains the ID. `verify_content` checks this relationship. Order by variety with `standard` first, then by `position` within each variety. Use standard position 0 for automatic playback and the main play button.

| Column | Type | Meaning |
| --- | --- | --- |
| `item_kind` | `TEXT` | `character` or `word`. |
| `item_id` | `INTEGER` | ID from the table named by `item_kind`. A `word` pronunciation belongs to a multi-character card. |
| `variety` | `TEXT` | `standard`, `erhua`, `full_tone`, `taiwan`, or `southern`. Southern pronunciations are for listening practice. |
| `position` | `INTEGER` | Zero-based order of readings for this item and variety. |
| `pinyin` | `TEXT` | Lowercase numbered syllables separated by single spaces. `v` represents ü and `5` marks the neutral tone. |
| `pinyin_marks` | `TEXT` | Corresponding display syllables with tone marks and single spaces for ruby alignment. Neutral syllables are unmarked. |
| `audio_key` | Nullable `TEXT` | Extensionless bundled audio lookup key. |
| `source` | `TEXT` | Reading provenance, currently `cedict`, `unihan`, `derived`, or `propagated`. CC-CEDICT character headwords may be ordered with help from Unihan. |

Single-syllable character audio uses `syl/<numbered-pinyin>`. A standard word uses `word/<word>`, for example `word/朋友`. Other readings use `var/<variety>/<item>` for the first reading of that variety. Further readings use a suffix of `/<numbered-pinyin>` with hyphens between syllables. Consumers use the stored audio key. Example sentence audio uses `sent/<word>`, for example `sent/朋友`.

## `gloss`

The primary key is `(item_kind, item_id, lang, position)`. The first English gloss is primary. Additional English glosses are stored as synonyms and accepted meanings. The base database takes its English glosses from CC-CEDICT.

| Column | Type | Meaning |
| --- | --- | --- |
| `item_kind` | `TEXT` | `character` or `word`. |
| `item_id` | `INTEGER` | ID from the table named by `item_kind`. A `word` gloss belongs to a multi-character card. The verifier checks the relationship. |
| `lang` | `TEXT` | Language code: `en`, with `fr` and `es` added by the translation merge. |
| `text` | `TEXT` | Gloss or accepted synonym. |
| `kind` | `TEXT` | `primary` or `synonym`. |
| `position` | `INTEGER` | Zero-based order within an item and language. |

## `example_word`

The primary key is `(character_id, position)`. Example spellings are unique per character. Ranked examples precede eligible CC-CEDICT examples outside the word deck.

| Column | Type | Meaning |
| --- | --- | --- |
| `character_id` | `INTEGER` | Foreign key to the character being illustrated. |
| `position` | `INTEGER` | Display order, from 0 to 2. |
| `word` | `TEXT` | Simplified example spelling, also available when the example is outside the ranked deck. |
| `pinyin_marks` | `TEXT` | Space-separated marked syllables for the example. |
| `word_id` | Nullable `INTEGER` | Foreign key to the example's `word.id` when ranked. |
| `en` | Nullable `TEXT` | First English CC-CEDICT gloss for the example's reading. Filled only when `word_id` is NULL. |

For ranked examples, use `word_id` to read `gloss` rows with `item_kind = 'word'` and `item_id = word_id`. Select the requested language, falling back to English, and read glosses in `position` order. For unranked examples, display `example_word.en` directly.

## `sentence`

The base build creates this table empty. The translation merge adds one row per word card with an example sentence.

| Column | Type | Meaning |
| --- | --- | --- |
| `word_id` | `INTEGER PRIMARY KEY` | Foreign key to the word card illustrated by the sentence. |
| `hanzi` | `TEXT` | Simplified Chinese sentence. |
| `pinyin_marks` | `TEXT` | Marked pinyin for display. |
| `en` | `TEXT` | English translation. |
| `fr` | `TEXT` | French translation. |
| `es` | `TEXT` | Spanish translation. |

## `sentence_token`

The base build creates this table empty. Build tokens after merging translations and categories. From the repository root, run the following commands in order.

```sh
cd tools
uv run python -m hanzi_tools.verify_gloss
uv run python -m hanzi_tools.merge_gloss --rebuild
uv run python -m hanzi_tools.merge_categories
uv run python -m hanzi_tools.tokens
```

The primary key is `(word_id, position)`. Read in `position` order. Tokens reproduce `sentence.hanzi` exactly and include the word card illustrated by the sentence. Multi-character deck words take precedence in forward longest-match order. If the card word is absent from that split, reserve its first occurrence and segment the text on each side. Each punctuation mark is a separate token. Rebuild the tokens after updating the sentences, since replacing a sentence deletes its old tokens.

| Column | Type | Meaning |
| --- | --- | --- |
| `word_id` | `INTEGER` | Foreign key to `sentence.word_id`. |
| `position` | `INTEGER` | Zero-based token order within the sentence. |
| `start` | `INTEGER` | Zero-based Unicode scalar offset in `sentence.hanzi`. |
| `text` | `TEXT` | Exact text at that offset. |
| `item_kind` | `TEXT` | `word`, `character`, or `punctuation`. |
| `item_id` | Nullable `INTEGER` | Matching `word.id` for a multi-character deck word or `character.id` for a single deck character. NULL for punctuation. |

## `category`

The base build creates this table empty. The category merge supplies the rows and links each word card with `word.category`.

| Column | Type | Meaning |
| --- | --- | --- |
| `id` | `TEXT PRIMARY KEY` | Stable category identifier used by `word.category`. |
| `position` | `INTEGER UNIQUE` | Category display order. |
| `en` | `TEXT` | English label. |
| `fr` | `TEXT` | French label. |
| `es` | `TEXT` | Spanish label. |
| `symbol` | `TEXT` | SF Symbol name. |

## `meta`

| Column | Type | Meaning |
| --- | --- | --- |
| `key` | `TEXT PRIMARY KEY` | Metadata name. |
| `value` | `TEXT` | Metadata value serialized as text. |

Version 1 uses `schema_version` (also recorded in `PRAGMA user_version`), `character_count`, `word_count`, `word_card_count`, `build_date` (UTC date in ISO format), and `sources` (JSON array of source records with their revisions or checksums, licence and attribution details).

## Translation inputs

`Content/items/chars.tsv` and `Content/items/words.tsv` are UTF-8 TSVs in rank order. Their headers are `rank`, `item`, `pinyin_marks`, and `en`. Multiple standard readings are joined by ` / ` and English glosses by `; `. The words TSV includes single-character words, using their character readings and glosses. Translation tickets derive their target set from the database, where `word.is_card` identifies word cards.

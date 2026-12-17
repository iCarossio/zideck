# Gloss data

Write one UTF-8 JSON object per line in `Content/gloss/<shard>.jsonl`. Use the same basename as the corresponding input TSV. The [writing guide](../../docs/gloss-guide.md) defines the editorial rules and gives ten worked records.

## Input files

`inputs/MANIFEST.tsv` assigns each target to one input file with columns `kind`, `item`, `rank`, and `file`. Keep the kind, item and rank as assigned. Character ranks and word ranks are separate. The word shards contain only word cards, so gaps in word rank are expected.

Each input TSV has `rank`, `item`, `pinyin`, `en`, and `fr`. The last three fields are JSON arrays inside TSV cells. Pinyin lists the standard readings in card order. English glosses are the database's CC-CEDICT-derived glosses. French is the CFDICT reference for the simplified headword, or `[]` when CFDICT has no entry.

Word TSVs also carry `allowed_vocab_added` and `allowed_through_rank`. The first row in each shard lists the full allowed vocabulary for that target. For every later row, append its `allowed_vocab_added` JSON array to the list accumulated within that shard. The result is the ranked vocabulary through `allowed_through_rank`, including single-character words. The target word itself may always appear.

These inputs are immutable for translation tickets. To regenerate from the repository root:

```sh
uv run --project tools python -m hanzi_tools.gloss_inputs
```

The CFDICT reference column is an extract of CFDICT by Chine Informations and its contributors, released under CC BY-SA 3.0 Unported. [CFDICT project and licence](https://chine.in/mandarin/dictionnaire/CFDICT/)

## Output files

Every object has `kind`, `item`, `rank`, `en`, `fr`, `es`, and `syn`. Each language array starts with the primary gloss. The `syn` object has separate `en`, `fr`, and `es` arrays. Character records end there. Word records add a `sentence` object with `hanzi`, `pinyin`, `en`, `fr`, and `es`. A separate reviewer adds `sentence_review` with boolean `natural` and string fields `by` and `note`.

From the repository root, verify one complete shard or the whole deck:

```sh
uv run --project tools python -m hanzi_tools.verify_gloss Content/gloss/words-0001.jsonl --allow-unreviewed
uv run --project tools python -m hanzi_tools.verify_gloss Content/gloss/words-0001.jsonl
uv run --project tools python -m hanzi_tools.verify_gloss
```

Use the first command during writing and the second after review. The third requires every shard in the manifest. Each command returns 1 for any failure and prints records, failures, and warnings for each file.

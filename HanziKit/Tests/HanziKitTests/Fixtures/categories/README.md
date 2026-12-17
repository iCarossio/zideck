# Categories test fixture

`content.sqlite` is a sampled SQLite content database with all 24 categories, 120 labelled word cards, one unlabelled single-character word, and the deck characters required by those words.

Rebuild it from `tools/`:

```sh
uv run python -m hanzi_tools.categories fixture ../HanziKit/Tests/HanziKitTests/Fixtures/categories/content.sqlite
```

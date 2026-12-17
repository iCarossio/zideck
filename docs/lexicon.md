# Offline meaning lexicon

From `tools/`, run `uv run python -m hanzi_tools.lexicon`. The builder verifies the SHA-256 of each release against its record in `Content/sources/` and writes `Content/lexicon.sqlite`. It reads English lemmas and edges from Open English WordNet 2024. French WOLF and Spanish MCR supply their own lemmas and synset memberships, aligned to OMW English (Princeton WordNet 3.0) by each synset's Interlingual Index (`ili`) so adjective satellites (`-s` in OMW English, `-a` in French and Spanish) keep their relations. [Open English WordNet 2024 release](https://github.com/globalwordnet/english-wordnet/releases/tag/2024-edition), [Open Multilingual WordNet 2.0 release](https://github.com/omwn/omw-data/releases/tag/v2.0).

## Normalisation

Apply the full normalisation rules to whole learner answers, whole accepted glosses and whole source lemmas (`normalize(text, lang)` in `tools/hanzi_tools/lexicon.py`):

1. Lowercase and apply canonical Unicode decomposition (NFD). Remove all Unicode marks (category `M`). Map the curly apostrophe `’` to ASCII `'` and delete all other punctuation (category `P`). Hyphens and underscores are deleted.
2. Collapse whitespace to single ASCII spaces. Trim leading spaces and apostrophes.
3. For English, strip a leading `to `. Strip one leading article for the language. The lists are English `the a an`, French `le la les l' un une` and Spanish `el la los las un una`. Whole-word articles must end at a space or the end of the string. The French `l'` may touch the next word. French also strips a leading reflexive `se `, bare `se`, or `s'` after the article step.
4. Delete remaining apostrophes and collapse and trim whitespace again.

For example, `“To   the CAFÉ!”` becomes `cafe`, `L’eau-de-vie` becomes `eaudevie`, `S’HABILLER` becomes `habiller` and `¡Las NIÑAS!` becomes `ninas`.

For the vocabulary filter, each entry of `wordfreq.top_n_list(lang, limit)` (wordfreq 3.1.1) undergoes Unicode cleanup only (`clean_unicode(text)`: lowercase, NFD, strip Unicode marks `M` and punctuation `P`, collapse whitespace) — articles and reflexives are never stripped from vocabulary words. A normalised lemma is retained only when every space-delimited word appears in that cleaned vocabulary, which keeps multiword lemmas containing articles such as `in a flash` and `in the end`. The builder tries vocabulary limits of 50,000, 40,000 and 30,000 words in order and keeps the first vacuumed database at or under 15,000,000 bytes.

## Schema and lookup

The database stores integer-keyed lemmas and compact undirected relations:

```sql
CREATE TABLE lemma (
    id INTEGER PRIMARY KEY,
    lang TEXT NOT NULL,
    text TEXT NOT NULL,
    UNIQUE(lang, text)
);
CREATE TABLE relation (
    a INTEGER NOT NULL,
    b INTEGER NOT NULL,
    kind INTEGER NOT NULL,
    PRIMARY KEY (a, b),
    CHECK (a < b),
    CHECK (kind IN (1, 2))
) WITHOUT ROWID;
CREATE TABLE meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
) WITHOUT ROWID;
```

`kind` is `1` for `synonym` and `2` for `related`. Every pair is stored once with `a < b` and within a single language; identical lemmas have no row. To query a normalised answer and a normalised accepted gloss in language `lang`:

1. Look up both lemma IDs:
   ```sql
   SELECT id FROM lemma WHERE lang = ? AND text = ?;
   ```
2. If both IDs exist and `id1 != id2`, query the relation using `a = min(id1, id2)` and `b = max(id1, id2)`:
   ```sql
   SELECT kind FROM relation WHERE a = ? AND b = ?;
   ```

Shared synset membership gives `1` (`synonym`). Direct one-hop synset edges give `2` (`related`): hypernyms, hyponyms and their instance variants, similarity, also-see, attributes, entailment, causation and part-whole relations. Derivation, domain, exemplification and opposition edges are excluded. A synonym takes precedence over a related row, including when multiple senses supply evidence for the same pair.

`meta(key, value)` stores release revisions, URLs, licences, credits, the OMW archive licence notices, the UTC build date, `wordfreq_version`, `vocabulary_limit` and the per-language counts (`counts.<lang>.lemmas`, `counts.<lang>.synonym`, `counts.<lang>.related`, where relation counts are stored unordered pairs). The French data is a frequency-filtered, normalised extraction of WOLF with projected Princeton WordNet relations; its source archive and CeCILL-C terms remain available through `Content/sources/omw-fr.json` and the OMW release. The coverage report uses only stored relations and takes the strongest result (`synonym` over `related`) across the accepted glosses in each answer's language.

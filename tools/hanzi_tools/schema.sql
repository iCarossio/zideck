PRAGMA user_version = 1;

CREATE TABLE character (
    id INTEGER PRIMARY KEY,
    char TEXT NOT NULL UNIQUE CHECK (length(char) = 1),
    rank INTEGER NOT NULL UNIQUE CHECK (rank > 0),
    batch INTEGER NOT NULL CHECK (batch = (rank - 1) / 20 + 1)
);

CREATE TABLE category (
    id TEXT NOT NULL PRIMARY KEY,
    position INTEGER NOT NULL UNIQUE CHECK (position >= 0),
    en TEXT NOT NULL,
    fr TEXT NOT NULL,
    es TEXT NOT NULL,
    symbol TEXT NOT NULL
);

CREATE TABLE word (
    id INTEGER PRIMARY KEY,
    word TEXT NOT NULL UNIQUE CHECK (length(word) > 0),
    rank INTEGER NOT NULL UNIQUE CHECK (rank > 0),
    is_card INTEGER NOT NULL CHECK (is_card = (length(word) > 1)),
    has_translations INTEGER NOT NULL DEFAULT 0 CHECK (has_translations IN (0, 1)),
    category TEXT REFERENCES category(id)
);

CREATE TABLE word_char (
    word_id INTEGER NOT NULL REFERENCES word(id),
    position INTEGER NOT NULL CHECK (position >= 0),
    character_id INTEGER REFERENCES character(id),
    PRIMARY KEY (word_id, position)
);

CREATE TABLE pronunciation (
    item_kind TEXT NOT NULL CHECK (item_kind IN ('character', 'word')),
    item_id INTEGER NOT NULL,
    variety TEXT NOT NULL CHECK (variety IN ('standard', 'erhua', 'full_tone', 'taiwan', 'southern')),
    position INTEGER NOT NULL CHECK (position >= 0),
    pinyin TEXT NOT NULL,
    pinyin_marks TEXT NOT NULL,
    audio_key TEXT,
    source TEXT NOT NULL,
    PRIMARY KEY (item_kind, item_id, variety, position),
    UNIQUE (item_kind, item_id, variety, pinyin)
);

CREATE TABLE gloss (
    item_kind TEXT NOT NULL CHECK (item_kind IN ('character', 'word')),
    item_id INTEGER NOT NULL,
    lang TEXT NOT NULL,
    text TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('primary', 'synonym')),
    position INTEGER NOT NULL CHECK (position >= 0),
    PRIMARY KEY (item_kind, item_id, lang, position)
);

CREATE TABLE example_word (
    character_id INTEGER NOT NULL REFERENCES character(id),
    position INTEGER NOT NULL CHECK (position BETWEEN 0 AND 2),
    word TEXT NOT NULL CHECK (length(word) > 1),
    pinyin_marks TEXT NOT NULL,
    word_id INTEGER REFERENCES word(id),
    en TEXT,
    CHECK ((word_id IS NULL) = (en IS NOT NULL)),
    PRIMARY KEY (character_id, position),
    UNIQUE (character_id, word)
);

CREATE TABLE sentence (
    word_id INTEGER PRIMARY KEY REFERENCES word(id),
    hanzi TEXT NOT NULL,
    pinyin_marks TEXT NOT NULL,
    en TEXT NOT NULL,
    fr TEXT NOT NULL,
    es TEXT NOT NULL
);

CREATE TABLE sentence_token (
    word_id INTEGER NOT NULL REFERENCES sentence(word_id) ON DELETE CASCADE,
    position INTEGER NOT NULL CHECK (position >= 0),
    start INTEGER NOT NULL CHECK (start >= 0),
    text TEXT NOT NULL CHECK (length(text) > 0),
    item_kind TEXT NOT NULL CHECK (item_kind IN ('word', 'character', 'punctuation')),
    item_id INTEGER,
    CHECK ((item_kind = 'punctuation') = (item_id IS NULL)),
    PRIMARY KEY (word_id, position)
);

CREATE TABLE meta (
    key TEXT NOT NULL PRIMARY KEY,
    value TEXT NOT NULL
);

# Writing glosses and example sentences

Open the assigned input TSV in [Content/gloss](../Content/gloss/README.md). Copy the item and rank exactly and use the shard's kind. Use CC-CEDICT and CFDICT to check senses and readings. Write the card glosses in your own words.

## Glosses and accepted answers

- Start each language with the most common modern meaning a beginner can use. Put other common senses in later glosses and use a later gloss to identify a bound character's example compound. Keep the primary gloss to four words and every gloss and synonym to 40 characters.
- Use neutral, modern mainland Mandarin as the reference. Give slang, dialect, literary senses, and regional readings secondary treatment only when they help explain a common use of the item.
- Explain grammar in plain language. For 的, say what it does in possession or description and accept answers like “of”, “possessive”, or “particle”. For 了, teach completed action and change of state. Learners may type “completion” or “change of state”.
- Name the role of a measure word. For 个, teach the general-purpose classifier and accept “classifier”, “counter”, or “measure word”. If a measure word is specific, name what it counts.
- For a character taught as part of a word, show the sense of its most common compound. For 朋, use “friend” and put “in 朋友” in a secondary English gloss. Keep French and Spanish glosses in their own language.
- Write French and Spanish verbs in the infinitive, adjectives in the masculine singular, and nouns without an article. Keep accents. Use ordinary French and Spanish vocabulary, with identical cognates where they are genuinely the right gloss and the verifier allows them.
- Give three to eight answers in each `syn` list. Include different words, short phrases, or function labels a learner might type. Changes in case, accents, punctuation, or a leading article do not create a distinct answer. Keep pinyin out of glosses and synonyms, including parenthetical annotations such as `manger (chi)`. When a reading is spelled like a translation, use the translation in its usual grammatical role. For example, French and Spanish `de` can gloss the possessive particle 的, and `yuan` can gloss the currency unit 元. Reread glosses for ambiguous transliterations during review.

## Sentences for word cards

Write the simplest natural sentence a teacher would say to a beginner. Prefer the present tense or an everyday request when appropriate. Use standard Putonghua vocabulary and no names beyond 小王 or 北京. Show the common meaning taught by the card and translate the whole sentence naturally into English, French, and Spanish.

Use at most ten Han characters. The target must be one token in greedy longest-match segmentation over the database's 8,000 highest-ranked words. Write sentences without spaces between Han characters. The verifier ignores whitespace when finding token boundaries. Use the top 500 words and words ranked before the target for the rest of the sentence. Read a vocabulary warning as a prompt to simplify. The verifier fails when segmentation produces a token outside the top 8,000.

Write numbered pinyin with spaces between syllables and tone 5 for neutral tone. Give one syllable per Han character, with no punctuation in the pinyin. Use the standard dictionary reading for the sense in the sentence. For 东西 meaning “thing”, write `dong1 xi5`. The east–west sense uses `dong1 xi1`. Use the citation tones `yi1` and `bu4` when 一 and 不 have those dictionary tones. The verifier compares each syllable against pypinyin and the ranked word's standard reading, accepting regular 一 and 不 sandhi and supported full tones for repeated syllables and the same senses of 喜欢 and 朋友. A mismatch is a warning when a dictionary reading of the character or word matches (or in reduplication neutral tone), and a failure only when no dictionary reading matches. A file fails if warnings affect more than 5% of its records. Reread the sentence and resolve each pinyin warning during review.

## Writing and review

The first character shard starts with a 25-record pilot. Measure time per record before filling the shard and report throughput to the coordinator. If the assigned shard is too large for one run, the coordinator re-splits the targets. Keep the manifest disjoint and complete. A pilot file will report missing records until its shard is filled.

Writers use `--allow-unreviewed` for word shards and leave `sentence_review` out. A different model checks every sentence for naturalness, the intended sense, the token boundary, the reading, and the translations. The reviewer writes the verdict with their model name in `by` and an observation in `note`. Rewrite rejected sentences and have the reviewer record a new verdict. A file is complete only after every sentence has `natural: true` and strict verification passes.

The reviewer also reads a random sample of 40 complete records per file. Three or more wrong records reject the file. Correct sampled errors before acceptance.

## Ten worked examples

The ranks below come from the input manifest. The word examples show the writer's format before the independent review.

1. **的, possession.** Name the function and accept the short cue “of”.

   ```json
   {"kind":"character","item":"的","rank":1,"en":["possessive particle"],"fr":["particule de possession"],"es":["partícula de posesión"],"syn":{"en":["of","possessive","particle"],"fr":["marque de possession","lien possessif","particule"],"es":["marca de posesión","enlace posesivo","partícula"]}}
   ```

2. **了, completion.** Include change of state as a second use.

   ```json
   {"kind":"character","item":"了","rank":5,"en":["completed action marker","change of state"],"fr":["marque d’action accomplie","changement d’état"],"es":["marca de acción completada","cambio de estado"],"syn":{"en":["completion","aspect particle","action finished"],"fr":["accomplissement","particule d’aspect","action terminée"],"es":["acción terminada","partícula aspectual","finalización"]}}
   ```

3. **个, general measure word.** Describe its use before a noun.

   ```json
   {"kind":"character","item":"个","rank":14,"en":["general measure word"],"fr":["classificateur général"],"es":["clasificador general"],"syn":{"en":["classifier","counter","counting word"],"fr":["mot de mesure","classificateur","unité de comptage"],"es":["palabra de medida","clasificador","unidad de conteo"]}}
   ```

4. **吗, yes-or-no question.** Teach what the particle does at the end of a question.

   ```json
   {"kind":"character","item":"吗","rank":37,"en":["yes-no question particle"],"fr":["particule interrogative"],"es":["partícula interrogativa"],"syn":{"en":["question marker","question particle","yes or no"],"fr":["marque de question","particule de question","interrogation fermée"],"es":["marca de pregunta","interrogación cerrada","pregunta de sí o no"]}}
   ```

5. **朋, a character in 朋友.** Give the compound as context for the meaning “friend”.

   ```json
   {"kind":"character","item":"朋","rank":392,"en":["friend","in 朋友"],"fr":["ami"],"es":["amigo"],"syn":{"en":["companion","pal","buddy"],"fr":["copain","camarade","compagnon"],"es":["compañero","camarada","colega"]}}
   ```

6. **行, common reading with multiple senses.** Lead with “to be okay” for xíng and include “trade” for háng.

   ```json
   {"kind":"character","item":"行","rank":68,"en":["to be okay","to walk","trade"],"fr":["convenir","marcher","métier"],"es":["valer","caminar","oficio"],"syn":{"en":["that works","all right","profession"],"fr":["aller","être acceptable","activité professionnelle"],"es":["estar bien","funcionar","profesión"]}}
   ```

7. **我们, a common pronoun.** 我们 is the full first token. 走 and 吧 are both in the top 500.

   ```json
   {"kind":"word","item":"我们","rank":10,"en":["we"],"fr":["nous"],"es":["nosotros"],"syn":{"en":["us","all of us","you and I"],"fr":["on","nous tous","toi et moi"],"es":["nosotras","todos nosotros","tú y yo"]},"sentence":{"hanzi":"我们走吧。","pinyin":"wo3 men5 zou3 ba5","en":"Let's go.","fr":"On y va.","es":"Vámonos."}}
   ```

8. **工作, to work.** 他 and 在 give a short sentence that illustrates the verb.

   ```json
   {"kind":"word","item":"工作","rank":122,"en":["to work","job"],"fr":["travailler","emploi"],"es":["trabajar","empleo"],"syn":{"en":["do one's job","occupation","employment"],"fr":["exercer un métier","activité professionnelle","travail"],"es":["ejercer un oficio","ocupación","labor"]},"sentence":{"hanzi":"他在工作。","pinyin":"ta1 zai4 gong1 zuo4","en":"He is working.","fr":"Il travaille.","es":"Está trabajando."}}
   ```

9. **出去, to go out.** Use 我 and 想 to give the word an everyday context.

   ```json
   {"kind":"word","item":"出去","rank":518,"en":["to go out"],"fr":["sortir"],"es":["salir"],"syn":{"en":["step outside","head out","leave"],"fr":["aller dehors","quitter les lieux","partir"],"es":["irse","marcharse","ir afuera"]},"sentence":{"hanzi":"我想出去。","pinyin":"wo3 xiang3 chu1 qu4","en":"I want to go out.","fr":"Je veux sortir.","es":"Quiero salir."}}
   ```

10. **吃饭, an ordinary meal.** Use both characters together and give complete sentence translations.

    ```json
    {"kind":"word","item":"吃饭","rank":1844,"en":["to have a meal"],"fr":["manger"],"es":["comer"],"syn":{"en":["eat","dine","get something to eat"],"fr":["prendre un repas","se restaurer","se nourrir"],"es":["tomar una comida","alimentarse","sentarse a comer"]},"sentence":{"hanzi":"我们一起吃饭。","pinyin":"wo3 men5 yi1 qi3 chi1 fan4","en":"We eat together.","fr":"Nous mangeons ensemble.","es":"Comemos juntos."}}
    ```

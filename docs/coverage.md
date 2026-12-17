# Coverage report

## Shipped deck (K2)

Deck source: `Content/content.sqlite`.

Coverage is the share of all Han-only token mass in each reference list covered by the deck. Prefixes use deck rank. Before the database is built, the blended rankings provide a provisional measurement.

- Jun Da characters (3,800 entries): **99.58%** (target ≥ 99.5%).
- SUBTLEX-CH words (9,500 entries): **95.25%** (target ≥ 95%).

K2: **PASS**.

### Characters

| First N | Jun Da (written) | SUBTLEX-CH (spoken) |
| --- | --- | --- |
| 1,000 | 88.18% | 93.32% |
| 2,000 | 96.71% | 98.72% |
| 2,500 | 98.22% | 99.45% |
| 3,000 | 99.00% | 99.77% |
| 3,500 | 99.42% | 99.90% |
| 3,800 | 99.58% | 99.94% |

### Words

| First N | SUBTLEX-CH (spoken) | wordfreq (blend) |
| --- | --- | --- |
| 1,000 | 79.70% | 61.12% |
| 2,000 | 85.68% | 70.50% |
| 3,000 | 88.82% | 75.70% |
| 5,000 | 92.09% | 81.46% |
| 8,000 | 94.50% | 85.93% |
| 9,500 | 95.25% | 87.34% |

## Corpus curves

Each corpus is ranked by its own token frequencies. These curves provide context for the deck sizes. The wordfreq character curve counts every character occurrence in each Han-only word, weighted by word frequency.

### Characters by corpus rank

| Top N | Jun Da (written) | SUBTLEX-CH (spoken) | wordfreq (blend) |
| --- | --- | --- | --- |
| 500 | 75.81% | 85.02% | 78.28% |
| 1,000 | 89.14% | 93.97% | 91.57% |
| 1,500 | 94.55% | 97.36% | 96.26% |
| 2,000 | 97.13% | 98.86% | 98.24% |
| 2,500 | 98.48% | 99.53% | 99.17% |
| 3,000 | 99.18% | 99.81% | 99.59% |
| 3,500 | 99.54% | 99.92% | 99.79% |
| 3,800 | 99.68% | 99.96% | 99.86% |
| 4,000 | 99.74% | 99.97% | 99.89% |
| 4,500 | 99.86% | 99.99% | 99.94% |
| 5,000 | 99.92% | 100.00% | 99.97% |

### Character ranks needed by coverage

| Coverage | Jun Da (written) | SUBTLEX-CH (spoken) | wordfreq (blend) |
| --- | --- | --- | --- |
| 95% | 1,566 | 1,111 | 1,313 |
| 98% | 2,285 | 1,668 | 1,916 |
| 99% | 2,838 | 2,076 | 2,375 |
| 99.5% | 3,424 | 2,470 | 2,848 |
| 99.8% | 4,220 | 2,983 | 3,535 |
| 99.9% | 4,818 | 3,360 | 4,081 |

### Words by corpus rank

| Top N | SUBTLEX-CH (spoken) | wordfreq (blend) |
| --- | --- | --- |
| 500 | 74.95% | 53.50% |
| 1,000 | 81.56% | 62.62% |
| 2,000 | 87.35% | 71.90% |
| 3,000 | 90.25% | 76.98% |
| 4,000 | 92.07% | 80.33% |
| 5,000 | 93.36% | 82.75% |
| 6,000 | 94.32% | 84.61% |
| 8,000 | 95.67% | 87.30% |
| 9,500 | 96.38% | 88.77% |
| 10,000 | 96.57% | 89.19% |
| 15,000 | 97.90% | 92.17% |
| 20,000 | 98.61% | 93.96% |
| 30,000 | 99.33% | 96.02% |

### Word ranks needed by coverage

| Coverage | SUBTLEX-CH (spoken) | wordfreq (blend) |
| --- | --- | --- |
| 95% | 6,895 | 24,221 |
| 98% | 15,575 | 52,422 |
| 99% | 24,272 | 83,700 |
| 99.5% | 34,282 | 125,919 |
| 99.8% | 49,183 | 189,527 |
| 99.9% | 61,470 | 230,129 |

Sources: [Jun Da](https://lingua.mtsu.edu/chinese-computing/statistics/char/list.php?Which=MO), [SUBTLEX-CH](https://www.ugent.be/pp/experimentele-psychologie/en/research/documents/subtlexch), [wordfreq 3.1.1](https://pypi.org/project/wordfreq/3.1.1/).

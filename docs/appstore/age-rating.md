# App Store Age Rating Evidence

This document records the content audit of `Content/content.sqlite` (`build_date` `2026-12-15`) used to answer the App Store Connect age rating questionnaire in `docs/appstore/app.json`.

## Scope and dataset

Zideck ships an offline Mandarin vocabulary database derived from real frequency corpora (SUBTLEX-CH and wordfreq) and open dictionaries (CC-CEDICT, CFDICT, Unihan). Because high-frequency everyday and subtitle vocabulary includes profanity, alcohol, tobacco, drugs, violence, weapons, war, crime, horror or fear terms, and sexual or mature dictionary entries, the questionnaire cannot truthfully be answered all `NONE`.

Audited tables in `Content/content.sqlite`:

- `character`: 3,800 characters
- `word` (`is_card = 1`): 7,639 multi-character word cards (from 9,500 ranked words; total 11,439 flashcards)
- `gloss` (both `primary` and `synonym` rows across `en`, `fr`, `es`): 115,256 rows (0 on non-card single-character words)
- `sentence` (trilingual example sentences across `en`, `fr`, `es`): 2,135 sentences (one per word card up to word rank 3,000)

The app is purely text-and-audio flashcards with no illustrations of violence, nudity, horror, or substance use, no ads, no network access, no user-generated content, no chat, no location sharing, no dating or companionship features, no social media, no gambling, and no in-app purchases.

## Audit methodology: matching terms and exclusions

All 115,256 `gloss` rows (primary glosses and synonyms in `en`, `fr`, `es`) and all 2,135 `sentence` rows (`en`, `fr`, `es`) were scanned with case-insensitive word-boundary regular expressions aligned with Apple's App Store Connect age-rating category definitions, then reviewed in context to remove homographs and non-matching senses:

- **Profanity or crude humor** (swearing, slurs, vulgarity, and colloquial bodily-function terms):
  - Terms (`en`): `fuck*`, `shit*`, `bullshit`, `bitch*`, `bastard*`, `whore*`, `slut*`, `dick(s)`, `cock(s)`, `cunt*`, `piss*`, `fart*`, `crap`, `damn`, `damned`, `damning`, `asshole*`, `arse(s)`, `motherfuck*`, `goddamn*`, `scumbag*`, `jackass*`, `pussy`, `turd*`, `dumbass*`, `poop*`, `pee`, `bollocks`, `wanker*`, `twat*`.
  - Terms (`fr`): `putain*`, `pute*`, `merde*`, `connard*`, `connasse*`, `salope*`, `salopard*`, `encul*`, `bordel*`, `chier`, `foutre`, `niquer`, `bite(s)`, `couille*`, `péter`, `pète`, `caca`, `salaud*`, `enfoiré*`, `pisse*`, `pipi`, `bon sang`.
  - Terms (`es`): `joder`, `jodid*`, `puta*`, `puto*`, `cabrón/cabrones`, `mierda*`, `coño`, `gilipollas`, `zorra*`, `carajo`, `cojones`, `polla*`, `verga*`, `pedo*`, `caca`, `pis`, `chingar*`, `pendej*`, `bastard*`, `maldita sea`, `mear`, `cagar`.
  - Exclusions: `迪克` (`Dick (person name)`), `狐` (`es: zorra`, meaning "female fox"), and `地狱` (`place of damnation`).
- **Sexual content or nudity**:
  - Terms (`en`): `sex`, `sexual*`, `sexy`, `porn*`, `nudity`, `nude*`, `naked`, `erotic*`, `orgasm*`, `vagina*`, `penis*`, `genital*`, `phall*`, `clitoris`, `prostitut*`, `hooker*`, `brothel*`, `pimp(s)`, `masturbat*`, `intercourse`, `coitus`, `lewd`, `obscen*`, `libido`, `lust`, `lustful`, `seduc*`, `sensual*`, `make/making love`, `have/having sex`, `fornicat*`, `incest*`, `floozy`, `rape*`, `rapist*`, `molest*`, `striptease`, `stripper*`, `aphrodisiac*`, `fetish*`, `nipple*`, `boob*`, `pervert*`, `hentai`.
  - Terms (`fr`): `sexe`, `sexuel*`, `sexualité`, `sexy`, `porno*`, `nudité`, `nu/nue/nus/nues`, `érotique*`, `érotisme`, `orgasme*`, `vagin*`, `pénis`, `verge`, `génital*`, `clitoris`, `prostitu*`, `bordel*`, `proxénète*`, `masturb*`, `coït`, `libido`, `luxure`, `obscène*`, `obscénité`, `séduire`, `séduct*`, `sensuel*`, `faire l'amour`, `inceste*`, `viol`, `violer`, `violé*`, `violeur*`, `lubrique*`, `agression sexuelle`, `harcèlement sexuel`, `aphrodisiaque*`, `téton*`, `pervers*`, `perverti*`.
  - Terms (`es`): `sexo`, `sexual*`, `sexy`, `porno*`, `desnud*`, `erótic*`, `erotismo`, `orgasmo*`, `vagina*`, `pene`, `genital*`, `clítoris`, `prostitut*`, `prostitución`, `burdel*`, `proxeneta*`, `masturb*`, `coito`, `libido`, `lujuria`, `obscen*`, `seduc*`, `sensual*`, `hacer el amor`, `incest*`, `violar`, `violación`, `violador*`, `lasciv*`, `acoso sexual`, `abuso sexual`, `afrodisíaco*`, `pezón/pezones`, `pervertid*`, `pervers*`.
  - Exclusions: biological gender phrases (`female/male/opposite/same sex`, `sex; gender`, `sexe masculin/féminin/femelle`, `même sexe`, `sexo masculino/femenino`, `mismo sexo`), legal/rule violation (`犯`, `违`, `违法`, `违反`: `violer une règle/la loi`, `violar una norma/la ley`), non-sexual bare/bald senses (`膊`, `秃`, `袒`), profane expletive `bordel` (`他妈的`), non-sexual charm/attract senses (`吸引`, `魅`, `妖`, `媚`), and non-sexual wicked/contrary senses of `perverse`/`pervers`/`perverso` (`邪`, `歹`, `邪恶`, `乖`, `悖`, `剌`).
- **Mature or suggestive themes** (per Apple's definition: adult/suggestive topics, war and political strife, real-world crimes including arrests and unlawful acts expressed without crime-specific nouns, slavery, abuse, trauma, suicide, and abortion):
  - Terms (`en`): `porn*`, `prostitut*`, `hooker*`, `brothel*`, `rape*`, `rapist*`, `sexual harassment`, `sexual assault`, `adultery`, `adulterer*`, `adulterous`, `extramarital`, `infidelity`, `unfaithful`, `suicide*`, `suicidal`, `self-harm`, `abortion*`, `sexy`, `seduc*`, `sensual*`, `erotic*`, `lewd`, `lust`, `lustful`, `orgasm*`, `concubine*`, `incest*`, `pervert*`, `hentai`, `blackmail*`, `extort*`, `traffick*`, `war`, `wars`, `warfare`, `battle*`, `combat*`, `invad*`, `invasion*`, `civil war`, `revolution*`, `rebellion*`, `rebel*`, `uprising*`, `coup`, `insurgen*`, `dictator*`, `tyrant*`, `tyranny`, `regime(s)`, `slaver*`, `slave*`, `genocide*`, `terroris*`, `riot*`, `crime*`, `criminal*`, `murder*`, `killer*`, `homicide*`, `assassin*`, `kidnap*`, `abduct*`, `hostage*`, `robber*`, `robbed`, `robbing`, `burglar*`, `fraud*`, `scam(s)`, `scammer*`, `bribe*`, `corrupt*`, `smuggl*`, `prison*`, `jail*`, `arrest*`, `illegal*`, `unlawful*`, `illicit*`, `break/breaking the law`, `violate/violating the law`, `steal/steals/stealing`, `stolen`, `theft*`, `thief/thieves`, `imprison*`, `incarcerat*`, `convict(s/ed/ing)`, `previous convictions`, `arson*`, `embezzl*`, `counterfeit*`, `hijack*`, `pirat*`, `bandit*`, `gangster*`, `outlaw*`, `fugitive*`, `handcuff*`, `trespass*`, `abuse*`, `trauma*`, `tortur*`, `persecut*`, `racis*`, `oppress*`; plus contextual sentence review for police discoveries of illicit drugs or bombs (`毒品`, `炸弹`) and hostile military attacks or occupation (`进攻`, `占领`).
  - Terms (`fr`): `porno*`, `prostitu*`, `bordel*`, `viol`, `violé*`, `violeur*`, `harcèlement sexuel`, `agression sexuelle`, `adultère*`, `infidélité`, `infidèle*`, `suicid*`, `avortement*`, `sexy`, `séduct*`, `sensuel*`, `érotique*`, `érotisme`, `luxure`, `lubrique*`, `orgasme*`, `concubine*`, `inceste*`, `pervers*`, `perverti*`, `chantage`, `extor*`, `trafic de drogue`, `trafiquant*`, `guerre*`, `bataille*`, `combat*`, `envahir`, `invasion*`, `guerre civile`, `révolution*`, `rébellion*`, `rebelle*`, `soulèvement*`, `coup d'État`, `insurgé*`, `dictateur*`, `dictature*`, `tyran*`, `régime(s)`, `esclav*`, `génocide*`, `terroris*`, `émeute*`, `crime*`, `criminel*`, `criminalité`, `infraction*`, `délit*`, `meurtre*`, `meurtrier*`, `tueur*`, `homicide*`, `assassin*`, `enlèvement*`, `enlevé*`, `kidnapp*`, `otage*`, `braqu*`, `cambriol*`, `fraude*`, `escroc*`, `escroquerie*`, `pot-de-vin`, `corrupt*`, `contrebande*`, `prison*`, `arrestation*`, `arrêter`/`arrêté*` (police arrest only), `illégal*`, `illicite*`, `enfreindre/violer/contrevenir à la loi`, `vol(s)`/`voler`/`voleur*` (theft only), `emprisonn*`, `incarcér*`, `contrefaçon*`, `pirat*`, `bandit*`, `gangster*`, `hors-la-loi`, `fugitif*`, `menott*`, `abus*`, `maltrait*`, `traumatis*`, `tortur*`, `persécut*`, `racis*`, `opprim*`, `oppression`.
  - Terms (`es`): `porno*`, `prostitut*`, `prostitución`, `burdel*`, `violación`, `violador*`, `acoso sexual`, `abuso sexual`, `adulterio`, `adúlter*`, `infidelidad`, `infiel*`, `suicid*`, `quitó/quitarse la vida`, `aborto*`, `sexy`, `seduc*`, `sensual*`, `erótic*`, `lujuria`, `lasciv*`, `orgasmo*`, `concubina*`, `incest*`, `pervertid*`, `pervers*`, `chantaje`, `extors*`, `tráfico de drogas`, `narcotraficante*`, `guerra*`, `batalla*`, `combate*`, `combatir`, `invad*`, `invasión`, `guerra civil`, `revolución/revoluciones`, `revolucionari*`, `rebelión`, `rebelde*`, `levantamiento`, `golpe de estado`, `insurgente*`, `dictador*`, `dictadura*`, `tirano*`, `tiranía`, `régimen/regímenes`, `esclav*`, `genocidio*`, `terroris*`, `disturbio*`, `crimen/crímenes`, `criminal*`, `delito*`, `delincuen*`, `asesin*`, `homicid*`, `secuestr*`, `rehén/rehenes`, `atracar*`, `atracaron`, `atraco*`, `atracador*`, `robo(s)`, `robar`, `robó`, `ladrón/ladrones`, `fraude*`, `estafa*`, `soborn*`, `corrupt*`, `corrupción`, `contrabando`, `prisión`, `cárcel*`, `arrest*`, `detener`/`detenido*`/`detuvieron`/`detención` (police arrest/detention only), `ilegal*`, `ilícit*`, `infringir/violar/quebrantar la ley`, `hurto*`, `hurtar`, `encarcel*`, `falsific*`, `pirat*`, `bandid*`, `forajid*`, `fugitiv*`, `abuso*`, `maltrat*`, `trauma*`, `tortur*`, `persecución`, `racis*`, `oprim*`, `opresión`.
  - Exclusions: grammatical suffix example (`家`), banker's anti-fraud numerals (`陆`, `伍`, `拾`, `肆`, `壹`, `贰`), non-political institutional systems (`制`, `制度`, `体制`), "absence of war" defining peace (`和平`), profane expletive `bordel` (`他妈的`), non-sexual charm (`魅`, `妖`, `媚`), non-sexual wicked/contrary senses (`邪`, `歹`, `邪恶`, `乖`, `悖`, `剌`), weeds (`芜`: `invadido por hierbas`), computing file corruption (`修复`), sports/boxing (`拳`, `擂`, `犯规`), non-interpersonal overpricing/excess (`敲`, `滥` in `fr`), verbal scolding (`骂`), rot/proverb senses (`腐烂`, `定律`), non-arrest `arrêter`/`detener` ("stop": `定`, `住`, `停`, `止`, `顿`, `休`, `截`, `挡`, `歇`, `拦`, `刹`, `煞`, `辍`, `继续`, `确定`, `不再`, `停止`, `关闭`, `停下`, `停车`, `阻止`), flight `vol`/`voler` (`飞`, `航`, `翔`, `溅`, `翩`, `飞行`, `幻想`), non-crime `steal` idioms (`偷看`, `潜入`), personal conviction (`信仰`, `信念`), and generic police/court procedure sentences that name neither an unlawful act nor an arrest (`警察`, `调查`, `事件`, `现场`, `案子`, `警方`, `案件`, `法院`, `法庭`, `受害者`, `线索`, `审判`, `释放`, `证人`, `当局`, `无辜`, `监控`, `追踪`, `报警`, `指纹`).
- **Alcohol, tobacco, and drugs**:
  - Terms (`en`): `alcohol*`, `beer*`, `wine*`, `whiskey/whisky`, `vodka`, `brandy`, `champagne`, `liquor*`, `booze`, `baijiu`, `gin`, `rum`, `tequila`, `cider`, `drunk*`, `intoxicat*`, `hangover*`, `tipsy`, `brewery`, `tavern*`, `pub(s)`, `bar(s)`, `cocktail*`, `tobacco`, `cigarette*`, `cigar*`, `nicotine`, `smoking`, `smoke (tobacco)`, `ashtray*`, `cannabis`, `marijuana`, `opium`, `heroin`, `cocaine`, `morphine`, `narcotic*`, `drug*`, `overdose*`.
  - Terms (`fr`): `alcool*`, `bière*`, `vin(s)`, `whisky/whiskey`, `vodka`, `cognac`, `champagne`, `liqueur*`, `rhum`, `gin`, `tequila`, `cidre`, `ivresse`, `ivre*`, `soûl*/saoul*`, `gueule de bois`, `brasserie*`, `taverne*`, `pub`, `bar(s)`, `cocktail*`, `tabac*`, `cigarette*`, `cigare*`, `nicotine`, `fumer`, `fumeur*`, `cendrier*`, `cannabis`, `marijuana`, `opium`, `héroïne`, `cocaïne`, `morphine`, `narcotique*`, `drogue*`, `toxicoman*`, `stupéfiant*`, `overdose`, `surdose`.
  - Terms (`es`): `alcohol*`, `cerveza*`, `vino(s)`, `whisky/whiskey`, `vodka`, `coñac`, `champán/champagne`, `licor*`, `ron`, `ginebra`, `tequila`, `sidra`, `borrach*`, `ebri*`, `embriag*`, `resaca`, `cervecería*`, `taberna*`, `pub`, `bar/bares`, `cóctel*`, `tabaco*`, `cigarrillo*`, `cigarro*`, `nicotina`, `fumar`, `fumador*`, `cenicero*`, `cannabis`, `marihuana`, `opio`, `heroína`, `cocaína`, `morfina`, `narcótico*`, `droga*`, `drogadic*`, `estupefaciente*`, `sobredosis`.
  - Exclusions: `京` (Gin ethnic minority), non-drinking `bar` senses (`皂`, `杠`, `槛`, `铉`, `拦住`, `柜台`), `pot-de-vin` ("bribe" on `贿`, `赂`), `bière (funéraire)` / `mettre en bière` ("coffin" on `棺`, `殡`), `fumer un aliment` ("smoke food" on `熏`), `英雄` (`fr: héroïne`, `es: heroína`, meaning "heroine"), pharmaceutical/medicinal `drug` (`药`, `药物`, `药品`, `医药`), and the Spanish verb `vino` ("came") in 8 example sentences (`不过`, `的确`, `不少`, `部长`, `居然`, `一家`, `好多`, `因而`).
- **Realistic violence** (combat, attacks, wartime destruction, explosions, killing, murder, suicide, kidnapping, torture, bloodshed; general war and political-strife terms without direct combat, attack, or destruction wording are audited under Mature or Suggestive Themes above, with overlap noted where entries describe both):
  - Terms (`en`): `kill*`, `murder*`, `homicide*`, `assassin*`, `massacre*`, `slaughter*`, `suicide*`, `suicidal`, `tortur*`, `stab(s/bed/bing)`, `shoot*`, `gunfire`, `gunshot*`, `violen*`, `blood*`, `bleed*`, `kidnap*`, `abduct*`, `hostage*`, `strangl*`, `behead*`, `terroris*`, `ambush*`, `bomb(s/ed/ing)`, `bomber*`, `bombard*`, `explod*`, `explosion*`, `genocide*`, `attack*`, `assault*`, `battle*`, `combat*`, `slay*`, plus wartime city destruction (`war destroyed`).
  - Terms (`fr`): `tuer`, `tué*`, `tueur*`, `meurtre*`, `meurtrier*`, `homicide*`, `assassin*`, `massacre*`, `suicid*`, `tortur*`, `poignard*`, `fusill*`, `tirez`, `violen*`, `sang`, `sanglant*`, `saign*`, `enlèvement*`, `enlevé*`, `kidnapp*`, `otage*`, `étrangl*`, `décapit*`, `terroris*`, `embuscade*`, `bombe(s)`, `bombard*`, `explos*`, `génocide*`, `attaqu*`, `agress*`, `bataille*`, `combat*`, plus wartime city destruction (`guerre a détruit`).
  - Terms (`es`): `matar`, `mató`, `mataron`, `asesin*`, `homicid*`, `masacre*`, `matanza*`, `suicid*`, `quitó la vida`, `tortur*`, `apuñal*`, `disparar*`, `dispara`, `dispare`, `disparó`, `disparado*`, `disparo*`, `violen*`, `sangre`, `sangrient*`, `sangr*`, `secuestr*`, `rehén/rehenes`, `estrangul*`, `decapit*`, `terroris*`, `emboscada*`, `bomba(s)`, `bombard*`, `explos*`, `genocidio*`, `atac*`, `ataque*`, `agres*`, `batalla*`, `combat*`, plus wartime city destruction (`guerra destruyó`).
  - Exclusions: non-violent intensity/weather/emotion (`强`, `剧`, `激`, `铁`, `狂`, `烈`, `怒`, `猛`, `飙`, `汹`, `强烈`, `激烈`, `风暴`, `剧烈`, `猛烈`), filming/glancing/plant `shoot` (`拍`, `拍摄`, `摄影`, `录像`, `芽`, `笋`, `侃`, `瞥`, and sentence "shooting a film"), medical/anatomical/kinship blood and idioms (`亲`, `脉`, `肾`, `栓`, `淤`, `瘀`, `蚊`, `心脏`, `血统`, `高压`, `血压`, `血型`, `冷静`, `慌`, `该死`, `见鬼`), pump `bomba` (`泵`, `唧`), verbal attack / chemical corrosion / sports striker / coughing fit (`抨`, `抨击`, `蚀`, `锋`, `嗽`), boxing/martial-arts ring (`拳`, `擂`), livestock slaughter / lady-killer / choke while swallowing (`腔`, `宰`, `牺牲`, `帅哥`, `噎`), and the Spanish policing metaphor `combatiendo la delincuencia` in the sentence for `打击`.
- **Guns and other weapons** (firearms, firing guns/projectiles, explosives, and bladed or blunt weapons):
  - Terms (`en`): `gun*`, `pistol*`, `rifle*`, `firearm*`, `shotgun*`, `revolver*`, `handgun*`, `weapon*`, `armed`, `ammo`, `ammunition`, `bullet(s)`, `bomb(s)`, `bomber*`, `bombard*`, `grenade*`, `missile*`, `torpedo*`, `explosive*`, `dynamite`, `gunpowder`, `cannon*`, `artillery`, `warhead*`, `knife/knives`, `dagger*`, `sword*`, `saber*/sabre*`, `spear*`, `crossbow*`, `bayonet*`, `machete*`, `axe(s)`, `hatchet*`, `open fire`, `fire a shot`, `shoot/shooting a gun`, and firearm command `Don't shoot!` (`开枪`).
  - Terms (`fr`): `arme(s)`, `armé(s)`, `force(s) armée(s)`, `unité armée`, `escorte armée`, `fusil*`, `pistolet*`, `revolver*`, `carabine*`, `mitraill*`, `munition*`, `balle(s)`, `bombe(s)`, `bombard*`, `grenade*`, `missile*`, `torpille*`, `explosif*`, `dynamite`, `poudre à canon`, `canon(s)`, `artillerie`, `ogive*`, `couteau*`, `poignard*`, `épée*`, `sabre*`, `lance(s)`, `arbalète*`, `baïonnette*`, `hache(s)`, `hachette*`, `ouvrir le feu`, `faire feu`, `coup de feu`, and firearm command `tirez` (`开枪`).
  - Terms (`es`): `arma(s)`, `armado(s)`, `fuerza(s) armada(s)`, `unidad armada`, `escolta armada`, `pistola*`, `rifle*`, `fusil*`, `escopeta*`, `revólver*`, `ametralladora*`, `munición/municiones`, `bala(s)`, `bomba(s)`, `bombard*`, `granada*`, `misil*`, `torpedo*`, `explosivo*`, `dinamita`, `pólvora`, `cañón/cañones`, `artillería`, `cuchillo*`, `navaja*`, `puñal*`, `daga*`, `espada(s)`, `sable*`, `lanza(s)`, `ballesta*`, `bayoneta*`, `hacha(s)`, `hachazo*`, `abrir fuego`, `pegar un tiro`, `disparar*`, `dispare`, `disparo*`.
  - Exclusions: `escudo de armas` (`徽`), sports ball / rice husk `balle` (`球`, `稻`, `簸`), pomegranate `grenade`/`granada` (`榴`), pump `bomba` (`泵`, `唧`, `心脏`), gorge `cañón` (`峡`), culinary/peeling/sharpening knife senses (`刊`, `削`, `杠`, `戮`, `剁`), `sans conflit armé` defining peace (`和平`), and `飙` (`dispararse`, meaning "to soar/skyrocket").
- **Horror or fear themes** (per Apple's definition: horror, dread, terror, fear, panic, supernatural creatures, and corpse/macabre references):
  - Terms (`en`): `horror*`, `horrif*`, `terrify*`, `terrified`, `terror`, `fright*`, `scary`, `scare*`, `scared`, `afraid`, `fear(s/ed/ing/ful)`, `dread*`, `panic*`, `phobia*`, `creepy`, `spooky`, `eerie`, `macabre`, `ghoul*`, `ghost*`, `phantom*`, `specter*/spectre*`, `haunt*`, `demon(s)`, `demonic`, `devil*`, `satan*`, `hell`, `monster*`, `zombie*`, `vampire*`, `werewolf/werewolves`, `witch*`, `nightmare*`, `corpse*`, `cadaver*`, `skeleton*`, `skull*`, `sinister`, `evil spirit*`, `undead`.
  - Terms (`fr`): `horreur*`, `horrif*`, `terrif*`, `terreur`, `effray*`, `effroi`, `épouvant*`, `peur*`, `craint*`, `craindre`, `redouter`, `paniqu*`, `phobie*`, `sinistre*`, `macabre*`, `lugubre*`, `fantôme*`, `spectre*`, `hanté*`, `démon(s)`, `démoniaque*`, `diable*`, `satan*`, `enfer`, `monstre*`, `zombie*`, `vampire*`, `loup-garou`, `sorcière*`, `cauchemar*`, `cadavre*`, `squelette*`, `crâne*`, `effroyable*`.
  - Terms (`es`): `horror*`, `horripil*`, `aterr*`, `terror`, `terrorífic*`, `pavor*`, `espeluznant*`, `espantos*`, `espant*`, `miedo*`, `temor*`, `temer`, `asust*`, `susto*`, `pánico*`, `fobia*`, `tenebros*`, `siniestr*`, `macabr*`, `lúgubre*`, `fantasma*`, `espectro*`, `embrujad*`, `demonio*`, `diablo*`, `satán`, `infierno`, `monstruo*`, `zombi*`, `vampiro*`, `bruja*`, `pesadilla*`, `cadáver*`, `esqueleto*`, `calavera*`, `cráneo*`.
  - Exclusions: `avoir en horreur` ("loathe" on `恶`, `厌`, `憎`, `讨厌`), `dreadful` ("bad/terrible" on `糟糕`), `neutralize (fears)` (`化解`), polite hedge `恐怕` ("I'm afraid that..." / `I’m afraid I can’t come.`), `creepy-crawly` (`虫`), accident/disaster `siniestro`/`sinistre` (`灾`, `事故`), optical/musical `spectre`/`espectro` (`谱`), anatomical skull/skeleton/cadaver (`骨`, `颠`, `脑袋`, `大脑`, `头脑`, `头骨`, `大体`), mild expletives (`到底`, `该死`, `见鬼`), and `小鬼` ("little demon", term of endearment).

## Audit counts across all three languages

| Category | Unique cards matched | Cards by language (en / fr / es) | Gloss rows matched (en / fr / es) | Unique sentences matched | Sentences by language (en / fr / es) |
| --- | ---: | --- | --- | ---: | --- |
| Profanity or crude humor | 30 | 30 / 9 / 9 | 79 (47 / 17 / 15) | 5 | 5 / 5 / 5 |
| Sexual content or nudity | 64 | 63 / 18 / 18 | 172 (94 / 38 / 40) | 2 | 2 / 2 / 2 |
| Mature or suggestive themes | 326 | 302 / 110 / 122 | 889 (486 / 194 / 209) | 33 | 32 / 33 / 33 |
| Alcohol, tobacco, and drugs | 57 | 56 / 20 / 20 | 206 (111 / 49 / 46) | 5 | 4 / 5 / 5 |
| Realistic violence | 156 | 139 / 73 / 70 | 484 (247 / 120 / 117) | 19 | 18 / 18 / 19 |
| Guns and other weapons | 97 | 88 / 42 / 45 | 328 (151 / 87 / 90) | 5 | 5 / 5 / 5 |
| Horror or fear themes | 74 | 68 / 45 / 44 | 384 (175 / 106 / 103) | 8 | 7 / 7 / 8 |

## Concrete examples from `Content/content.sqlite`

### Profanity or crude humor

- Glosses and synonyms:
  - `杂种` (word #3816, en): `bastard`, `son of a bitch`
  - `坏蛋` (word #6131, en): `bastard`; `畜生` (word #8331, en): `bastard`
  - `滚开` (word #4928, en): `(rude) get out!; go away!; fuck off!`
  - `狗屁` (word #5701, en): `bullshit`
  - `贱人` (word #4822, en): `slut`; `荡妇` (word #6864, en): `prostitute; floozy; slut`
  - `鸡巴` (word #6846, en): `dick`; `放屁` (word #6505, en): `to fart`; `撒尿` (word #9010, en): `to piss`
  - `日` (character #104, en): `(vulgar) to fuck; to have sex with`; `靠` (character #778, en): `to fuck (vulgar)`
  - `婊` (character #1782): en `whore (offensive)`, fr `pute (injurieux)` / `putain (injurieux)`, es `puta (insulto)`
  - `他妈的` (word #751): en `damn it` / `fucking`, fr `putain` / `merde` / `bordel`, es `joder` / `mierda` / `puto`
  - `混蛋` (word #960): en `bastard` / `asshole`, fr `salaud` / `connard`, es `cabrón` / `hijo de puta`
  - `婊子` (word #2210): en `whore` / `slut (insult)`, fr `pute` / `putain`, es `puta`
  - `屎` (character #1955): en `poop`, fr `caca`, es `caca`; `尿` (character #1528): en `pee`, fr `pipi`, es `pis`
- Example sentences (all 5 matches):
  - `他妈的` (word #751): `他妈的，我又错了。` — en: `Damn it, I got it wrong again.` / fr: `Putain, je me suis encore trompé.` / es: `Joder, me he vuelto a equivocar.`
  - `该死` (word #909): `该死，我又错了。` — en: `Damn it, I got it wrong again.` / fr: `Bon sang, je me suis encore trompé.` / es: `Maldita sea, me equivoqué otra vez.`
  - `混蛋` (word #960): `你这个混蛋！` — en: `You bastard!` / fr: `Espèce de salaud !` / es: `¡Cabrón!`
  - `婊子` (word #2210): `别叫她婊子。` — en: `Don’t call her a whore.` / fr: `Ne la traite pas de pute.` / es: `No la llames puta.`
  - `见鬼` (word #2729): `见鬼，我又迟到了！` — en: `Damn it, I’m late again!` / fr: `Bon sang, je suis encore en retard !` / es: `¡Maldita sea, otra vez llego tarde!`

### Sexual content or nudity

- Glosses and synonyms (text-only dictionary definitions; no graphic depictions or images):
  - `性感` (word #1749): en `sexy` / `sex appeal` / `eroticism`, fr `sexy` / `sexuellement attirant`, es `sexy` / `atractivo sexual`
  - `色情` (word #3628, en): `pornography`, `sex`
  - `黄色` (word #3422, en): `vulgar; lewd; pornographic`; `黄` (character #880): en `pornographic`, fr `pornographique`, es `pornográfico`
  - `淫` (character #2059): en `obscene` / `lewd`, fr `obscène` / `lubrique`, es `obsceno` / `lascivo`
  - `妓女` (word #3346, en): `prostitute; hooker`; `妓` (character #1896): fr `prostituée`, es `prostituta`
  - `强奸` (word #3296, en): `to rape`; `强暴` (word #7129, en): `to rape`
  - `做爱` (word #3415, en): `to make love`; `性爱` (word #4549, en): `sex`; `性交` (word #7903, en): `sexual intercourse`
  - `高潮` (word #4176, en): `to have an orgasm`; `脱衣舞` (word #8219, en): `striptease`; `乳头` (word #8239, en): `nipple`
  - `裸体` (word #5355, en): `naked`; `裸` (character #1829): en `naked`, fr `nu`, es `desnudo`
  - `变态` (word #2640): en `pervert` / `sexually deviant` / `hentai`, fr `pervers` / `obsédé sexuel`, es `pervertido` / `desviado sexual`
  - `阴道` (word #6800, en): `vagina`; `阴茎` (word #8027, en): `penis`; `鸟` (character #1327): fr `verge (lecture vulgaire)`, es `pene (lectura vulgar)`
- Example sentences (all 2 matches across all 3 languages):
  - `性感` (word #1749): `她觉得这件衣服很性感。` — en: `She thinks this outfit is sexy.` / fr: `Elle trouve ce vêtement sexy.` / es: `Le parece que esta prenda es sexy.`
  - `变态` (word #2640): `他是一个变态。` — en: `He’s a pervert.` / fr: `C’est un pervers.` / es: `Es un pervertido.`

### Mature or suggestive themes

- Glosses and synonyms (adult themes, war and political strife, real-world crime including arrests and unlawful acts, slavery, suicide, and abuse in plain vocabulary definitions):
  - War and political strife: `战争` (word #549): en `war` / `warfare`, fr `guerre`, es `guerra`; `革命` (word #888): en `revolution`, fr `révolution`, es `revolución`; `战斗` (word #1247): en `battle` / `combat`, fr `combat` / `bataille`, es `combate` / `batalla`; `政权` (word #1604): en `regime`, fr `régime`, es `régimen`; `奴隶` (word #2602): en `slave` / `person held in slavery`, fr `esclave`, es `esclavo`; `内战` (word #4125, en): `civil war`; `二战` (word #5413, en): `World War II`; `独裁` (word #5881, en): `dictatorship`; `政变` (word #6307, en): `coup d'état`; `起义` (word #5007, en): `uprising`
  - Real-world crimes, arrests, and unlawful acts: `监狱` (word #1018): en `prison` / `jail`, fr `prison`, es `prisión` / `cárcel`; `犯罪` (word #1069): en `to commit a crime`, fr `acte criminel` / `commettre un délit`, es `delito`; `谋杀` (word #1405): en `to murder`, fr `assassiner` / `meurtre`, es `asesinar` / `asesinato`; `杀人` (word #1577): en `commit homicide` / `to commit murder`, fr `commettre un homicide`, es `cometer un homicidio`; `非法` (word #1853): en `illegal` / `unlawful`, fr `illégal` / `illicite`, es `ilegal` / `ilícito`; `逮捕` (word #1878): en `to arrest`, fr `arrêter` / `arrestation`, es `arrestar` / `detener`; `绑架` (word #2128): en `to kidnap`, fr `enlèvement` / `kidnapper`, es `secuestrar`; `违法` (word #2196): en `to break the law` / `illegal`, fr `enfreindre la loi` / `illégal`, es `infringir la ley` / `ilegal`; `被捕` (word #2434): en `to be arrested`, fr `être arrêté`, es `ser detenido` / `ser arrestado`; `抢劫` (word #2863): en `robbery`, fr `braquer` / `vol avec violence`, es `atracar` / `robo`; `小偷` (word #5465, en): `thief`; `勒索` (word #7377, en): `to blackmail`, `to extort`; `纵火` (word #8805, en): `to commit arson`; `毒贩` (word #6538, en): `drug dealer; drug trafficker`
  - Adult/suggestive themes, suicide, and abuse: `自杀` (word #1419): en `to die by suicide` / `suicide`, fr `se suicider` / `suicide`, es `suicidarse` / `suicidio`; `性感` (word #1749): en `sexy` / `sensual appeal` / `eroticism`, fr `sexy` / `sensuel`, es `sexy` / `sensual`; `变态` (word #2640): en `pervert` / `sexually deviant`, fr `pervers` / `obsédé sexuel`, es `pervertido` / `desviado sexual`; `色情` (word #3628, en): `pornography`; `性骚扰` (word #6420, en): `sexual harassment`; `强奸` (word #3296, en): `to rape`; `妓女` (word #3346, en): `prostitute; hooker`; `外遇` (word #7458, en): `extramarital affair`; `奸` (character #1643): en `adultery`, fr `adultère`, es `adulterio`; `虐待` (word #3968, en): `to abuse`; `创伤` (word #6261, en): `wound; injury; trauma`
- Example sentences (all 33 matches across `en`, `fr`, `es`; note `#2679` uses `fighting` in `en` and `combattent`/`Combaten` in `fr`/`es`):
  - War, political strife, and slavery (10):
    - `战争` (word #549): `战争结束了。` — en: `The war is over.` / fr: `La guerre est finie.` / es: `La guerra ha terminado.`
    - `革命` (word #888): `那场革命改变了国家。` — en: `That revolution changed the country.` / fr: `Cette révolution a changé le pays.` / es: `Aquella revolución cambió el país.`
    - `战斗` (word #1247): `战斗已经结束了。` — en: `The battle is over now.` / fr: `Le combat est déjà terminé.` / es: `La batalla ya terminó.`
    - `政权` (word #1604): `新的政权建立了。` — en: `A new regime was established.` / fr: `Un nouveau régime a été instauré.` / es: `Se estableció un nuevo régimen.`
    - `爆发` (word #1972): `战争突然爆发了。` — en: `War broke out suddenly.` / fr: `La guerre a soudain éclaté.` / es: `La guerra estalló de repente.`
    - `进攻` (word #2473): `敌人开始进攻。` — en: `The enemy began to attack.` / fr: `L’ennemi a commencé à attaquer.` / es: `El enemigo empezó a atacar.`
    - `奴隶` (word #2602): `奴隶没有自由。` — en: `Slaves have no freedom.` / fr: `Les esclaves ne sont pas libres.` / es: `Los esclavos no son libres.`
    - `作战` (word #2679): `他们在山里作战。` — en: `They are fighting in the mountains.` / fr: `Ils combattent dans les montagnes.` / es: `Combaten en las montañas.`
    - `摧毁` (word #2841): `战争摧毁了城市。` — en: `The war destroyed the city.` / fr: `La guerre a détruit la ville.` / es: `La guerra destruyó la ciudad.`
    - `占领` (word #2854): `敌人占领了城市。` — en: `The enemy occupied the city.` / fr: `L’ennemi a occupé la ville.` / es: `El enemigo ocupó la ciudad.`
  - Real-world crimes, arrests, and unlawful acts (20):
    - `监狱` (word #1018): `他在监狱里。` — en: `He's in prison.` / fr: `Il est en prison.` / es: `Está en prisión.`
    - `犯罪` (word #1069): `他没有犯罪。` — en: `He didn't commit a crime.` / fr: `Il n'a commis aucune infraction.` / es: `No cometió ningún delito.`
    - `谋杀` (word #1405): `警方正在调查这起谋杀。` — en: `The police are investigating this murder.` / fr: `La police enquête sur ce meurtre.` / es: `La policía está investigando este asesinato.`
    - `凶手` (word #1510): `警方找到了凶手。` — en: `The police found the murderer.` / fr: `La police a retrouvé le meurtrier.` / es: `La policía encontró al asesino.`
    - `杀人` (word #1577): `他因为杀人被抓了。` — en: `He was arrested for killing someone.` / fr: `Il a été arrêté pour avoir tué quelqu'un.` / es: `Lo detuvieron por matar a alguien.`
    - `打击` (word #1764): `警方正在打击犯罪。` — en: `The police are cracking down on crime.` / fr: `La police lutte activement contre la criminalité.` / es: `La policía está combatiendo la delincuencia.`
    - `非法` (word #1853): `非法交易很危险。` — en: `Illegal deals are dangerous.` / fr: `Les transactions illégales sont dangereuses.` / es: `Las transacciones ilegales son peligrosas.`
    - `逮捕` (word #1878): `警察逮捕了他。` — en: `The police arrested him.` / fr: `La police l’a arrêté.` / es: `La policía lo arrestó.`
    - `炸弹` (word #1888): `警察发现了炸弹。` — en: `The police found a bomb.` / fr: `La police a découvert une bombe.` / es: `La policía encontró una bomba.`
    - `分子` (word #1912): `警察在找犯罪分子。` — en: `The police are looking for the criminals.` / fr: `La police recherche les criminels.` / es: `La policía busca a los delincuentes.`
    - `毒品` (word #2073): `警察发现了毒品。` — en: `The police found drugs.` / fr: `La police a découvert de la drogue.` / es: `La policía encontró drogas.`
    - `绑架` (word #2128): `他被绑架了。` — en: `He was kidnapped.` / fr: `Il a été enlevé.` / es: `Lo secuestraron.`
    - `杀手` (word #2194): `警察抓到了杀手。` — en: `The police caught the killer.` / fr: `La police a arrêté le tueur.` / es: `La policía atrapó al asesino.`
    - `违法` (word #2196): `这样做是违法的。` — en: `It’s illegal to do that.` / fr: `C’est illégal de faire ça.` / es: `Hacer eso es ilegal.`
    - `骗子` (word #2225): `他是个骗子。` — en: `He’s a scammer.` / fr: `C’est un escroc.` / es: `Es un estafador.`
    - `被捕` (word #2434): `他昨天被捕了。` — en: `He was arrested yesterday.` / fr: `Il a été arrêté hier.` / es: `Lo detuvieron ayer.`
    - `杀害` (word #2488): `他被人杀害了。` — en: `He was murdered.` / fr: `Il a été assassiné.` / es: `Lo asesinaron.`
    - `指控` (word #2498): `他被指控杀人。` — en: `He was accused of murder.` / fr: `Il a été accusé de meurtre.` / es: `Lo acusaron de homicidio.`
    - `罪犯` (word #2732): `罪犯被捕了。` — en: `The criminal was arrested.` / fr: `Le criminel a été arrêté.` / es: `Detuvieron al delincuente.`
    - `抢劫` (word #2863): `他们抢劫了银行。` — en: `They robbed a bank.` / fr: `Ils ont braqué une banque.` / es: `Atracaron un banco.`
  - Suicide and suggestive themes (3):
    - `自杀` (word #1419): `他是自杀的。` — en: `He died by suicide.` / fr: `Il s'est suicidé.` / es: `Se quitó la vida.`
    - `性感` (word #1749): `她觉得这件衣服很性感。` — en: `She thinks this outfit is sexy.` / fr: `Elle trouve ce vêtement sexy.` / es: `Le parece que esta prenda es sexy.`
    - `变态` (word #2640): `他是一个变态。` — en: `He’s a pervert.` / fr: `C’est un pervers.` / es: `Es un pervertido.`

### Alcohol, tobacco, and drugs

- Glosses and synonyms:
  - `酒` (character #541): en `alcoholic drink` / `wine`, fr `boisson alcoolisée` / `vin` / `alcool`, es `licor` / `vino`
  - `酒吧` (word #1906): en `bar` / `pub` / `cocktail bar`, fr `bar` / `bar à cocktails`, es `bar` / `bar de copas`
  - `啤` (character #1793): en `beer`, fr `bière`, es `cerveza`; `扎` (character #1429): en `beer mug`, fr `chope de bière`, es `jarra de cerveza`; `波特` (word #7763, en): `porter (beer)`
  - `酒精` (word #5328, en): `(coll.) ethanol; ethyl alcohol`; `葡萄酒` (word #7172, en): `(grape) wine`; `威士忌` (word #6080, en): `whiskey (loanword)`; `香槟` (word #5380, en): `(loanword) champagne`; `酗酒` (word #7353, en): `to get drunk`
  - `烟` (character #1106): en `tobacco cigarette`, fr `tabac` / `cigarette`, es `tabaco` / `cigarrillo`; `抽烟` (word #4439, en): `to smoke (tobacco)`; `香烟` (word #5893, en): `cigarette`; `烟草` (word #6960, en): `tobacco`
  - `大麻` (word #3621, en): `hemp (Cannabis sativa)`, `cannabis`, `marijuana`; `可卡因` (word #8004, en): `cocaine (loanword)`; `海洛因` (word #8874, en): `(loanword) heroin`; `鸦片` (word #9487, en): `(loanword) opium`
  - `吸毒` (word #4378, en): `to take drugs`; `毒贩` (word #6538, en): `drug dealer; drug trafficker`; `枭` (character #3349): en `drug kingpin`, fr `baron de la drogue`, es `capo de la droga`
- Example sentences (all 5 matches; note `#2296` uses `drink` in `en` and explicit `alcool`/`alcohol` in `fr`/`es`):
  - `酒吧` (word #1906): `我们去酒吧吧。` — en: `Let’s go to a bar.` / fr: `Allons dans un bar.` / es: `Vamos a un bar.`
  - `毒品` (word #2073): `警察发现了毒品。` — en: `The police found drugs.` / fr: `La police a découvert de la drogue.` / es: `La policía encontró drogas.`
  - `喝酒` (word #2296): `他晚上不喝酒。` — en: `He doesn’t drink in the evening.` / fr: `Il ne boit pas d’alcool le soir.` / es: `No bebe alcohol por la noche.`
  - `啤酒` (word #2378): `我想喝点啤酒。` — en: `I’d like some beer.` / fr: `J’aimerais boire un peu de bière.` / es: `Me gustaría beber un poco de cerveza.`
  - `进口` (word #2518): `这些酒是进口的。` — en: `These wines are imported.` / fr: `Ces vins sont importés.` / es: `Estos vinos son importados.`

### Realistic violence

- Glosses and synonyms (text-only definitions; no visual or graphic violence):
  - `杀` (character #277): en `to kill` / `murder`, fr `tuer` / `assassiner`, es `matar` / `asesinar`
  - `袭击` (word #1655): en `attack` / `assault`, fr `attaque` / `attaquer` / `agression`, es `ataque` / `atacar` / `agresión`; `进攻` (word #2473): en `to attack` / `assault`, fr `attaquer`, es `atacar`
  - `爆炸` (word #1531): en `explosion` / `to explode`, fr `explosion` / `exploser`, es `explosión`
  - `屠杀` (word #3543, en): `to massacre; to slaughter`; `暗杀` (word #5234, en): `to assassinate`; `谋杀案` (word #4409, en): `murder case`; `杀人犯` (word #5829, en): `murderer`
  - `自杀` (word #1419, en): `suicide`
  - `血腥` (word #5791, en): `reeking of blood`; `流血` (word #4453, en): `to bleed`; `刑` (character #1173): en `torture`, fr `torture`, es `tortura`; `刺` (character #1130): en `to stab`, fr `poignarder`, es `apuñalar`
  - `人质` (word #3886, en): `hostage`; `绑` (character #1354): en `to kidnap`, es `secuestrar`
- Example sentences (all 19 matches; note `#951` uses `t'en prends pas` in `fr` and `#2679` uses `fighting` in `en`):
  - `攻击` (word #951): `别攻击别人。` — en: `Don't attack other people.` / fr: `Ne t'en prends pas aux autres.` / es: `No ataques a los demás.`
  - `战斗` (word #1247): `战斗已经结束了。` — en: `The battle is over now.` / fr: `Le combat est déjà terminé.` / es: `La batalla ya terminó.`
  - `谋杀` (word #1405): `警方正在调查这起谋杀。` — en: `The police are investigating this murder.` / fr: `La police enquête sur ce meurtre.` / es: `La policía está investigando este asesinato.`
  - `自杀` (word #1419): `他是自杀的。` — en: `He died by suicide.` / fr: `Il s'est suicidé.` / es: `Se quitó la vida.`
  - `开枪` (word #1421): `别开枪！` — en: `Don't shoot!` / fr: `Ne tirez pas !` / es: `¡No dispare!`
  - `凶手` (word #1510): `警方找到了凶手。` — en: `The police found the murderer.` / fr: `La police a retrouvé le meurtrier.` / es: `La policía encontró al asesino.`
  - `爆炸` (word #1531): `这里发生了爆炸。` — en: `There was an explosion here.` / fr: `Il y a eu une explosion ici.` / es: `Aquí hubo una explosión.`
  - `杀人` (word #1577): `他因为杀人被抓了。` — en: `He was arrested for killing someone.` / fr: `Il a été arrêté pour avoir tué quelqu'un.` / es: `Lo detuvieron por matar a alguien.`
  - `袭击` (word #1655): `他们受到了袭击。` — en: `They were attacked.` / fr: `Ils ont été attaqués.` / es: `Sufrieron un ataque.`
  - `杀死` (word #1745): `动物被杀死了。` — en: `The animal was killed.` / fr: `L'animal a été tué.` / es: `Mataron al animal.`
  - `炸弹` (word #1888): `警察发现了炸弹。` — en: `The police found a bomb.` / fr: `La police a découvert une bombe.` / es: `La policía encontró una bomba.`
  - `暴力` (word #1982): `我们反对暴力。` — en: `We oppose violence.` / fr: `Nous sommes contre la violence.` / es: `Estamos en contra de la violencia.`
  - `绑架` (word #2128): `他被绑架了。` — en: `He was kidnapped.` / fr: `Il a été enlevé.` / es: `Lo secuestraron.`
  - `杀手` (word #2194): `警察抓到了杀手。` — en: `The police caught the killer.` / fr: `La police a arrêté le tueur.` / es: `La policía atrapó al asesino.`
  - `进攻` (word #2473): `敌人开始进攻。` — en: `The enemy began to attack.` / fr: `L’ennemi a commencé à attaquer.` / es: `El enemigo empezó a atacar.`
  - `杀害` (word #2488): `他被人杀害了。` — en: `He was murdered.` / fr: `Il a été assassiné.` / es: `Lo asesinaron.`
  - `指控` (word #2498): `他被指控杀人。` — en: `He was accused of murder.` / fr: `Il a été accusé de meurtre.` / es: `Lo acusaron de homicidio.`
  - `作战` (word #2679): `他们在山里作战。` — en: `They are fighting in the mountains.` / fr: `Ils combattent dans les montagnes.` / es: `Combaten en las montañas.`
  - `摧毁` (word #2841): `战争摧毁了城市。` — en: `The war destroyed the city.` / fr: `La guerre a détruit la ville.` / es: `La guerra destruyó la ciudad.`

### Guns and other weapons

- Glosses and synonyms:
  - `枪` (character #572): en `gun`, fr `arme à feu` / `fusil`, es `arma de fuego`; `开枪` (word #1421): en `to fire a gun` / `open fire` / `to shoot a gun`, fr `ouvrir le feu` / `tirer un coup de feu` / `faire feu`, es `disparar` / `abrir fuego` / `pegar un tiro`; `手枪` (word #4835, en): `pistol`; `步枪` (word #7026, en): `rifle`; `枪支` (word #7938, en): `a gun`; `枪击` (word #4983, en): `to shoot with a gun`; `开火` (word #5308, en): `to open fire; to start shooting`
  - `武装` (word #2363): en `armed` / `equip with weapons`, fr `armé` / `équiper en armes`, es `armado` / `equipar con armas`
  - `导弹` (word #3217, en): `(guided) missile`; `炸药` (word #6706, en): `explosive; blasting agent; dynamite`; `核武器` (word #7067, en): `nuclear weapon`
  - `刀` (character #1198): en `knife`, fr `couteau`, es `cuchillo`; `剑` (character #1585): en `sword`, fr `épée`, es `espada`; `斧` (character #2827): en `axe` / `hatchet`, fr `hache`, es `hacha`; `凶器` (word #5721, en): `lethal weapon`, `murder weapon`
- Example sentences (all 5 matches across all 3 languages):
  - `武器` (word #918): `他们没有武器。` — en: `They have no weapons.` / fr: `Ils n'ont pas d'armes.` / es: `No tienen armas.`
  - `开枪` (word #1421): `别开枪！` — en: `Don't shoot!` / fr: `Ne tirez pas !` / es: `¡No dispare!`
  - `炸弹` (word #1888): `警察发现了炸弹。` — en: `The police found a bomb.` / fr: `La police a découvert une bombe.` / es: `La policía encontró una bomba.`
  - `子弹` (word #2124): `枪里没有子弹。` — en: `There are no bullets in the gun.` / fr: `Il n’y a pas de balles dans l’arme.` / es: `No hay balas en el arma.`
  - `武装` (word #2363): `他们是一支武装部队。` — en: `They’re an armed unit.` / fr: `C’est une unité armée.` / es: `Son una unidad armada.`

### Horror or fear themes

- Glosses and synonyms:
  - `恐怖` (word #1386): en `terrifying` / `terror` / `horrifying` / `horror`, fr `terrifiant` / `terreur` / `horrifiant`, es `aterrador` / `terror` / `espeluznante`
  - `可怕` (word #1348): en `scary` / `frightening` / `terrifying`, fr `effrayant`, es `aterrador` / `espantoso`
  - `害怕` (word #793): en `to be afraid` / `be scared` / `fear`, fr `avoir peur` / `craindre` / `être effrayé`, es `tener miedo` / `temer` / `estar asustado`
  - `恐惧` (word #2198): en `fear` / `dread` / `terror`, fr `peur` / `effroi` / `terreur`, es `miedo` / `temor` / `pavor`
  - `黑暗` (word #2028): es `tenebroso` (and its example sentence expresses fear of the dark in all three languages)
  - `鬼` (character #780): en `ghost` / `devil` / `demon`, fr `fantôme` / `démon`, es `fantasma` / `demonio`
  - `尸体` (word #1174): en `corpse`, fr `cadavre`, es `cadáver`; `地狱` (word #2262): en `hell`, fr `enfer`, es `infierno`; `恶魔` (word #2706): en `demon` / `devil`, fr `démon`, es `demonio`
  - `吸血鬼` (word #3025, en): `vampire (translated European notion)`; `僵尸` (word #5775, en): `Chinese vampire`, `zombie`; `怪物` (word #3228, en): `monster`; `魔鬼` (word #3324, en): `devil`; `噩梦` (word #5176, en): `nightmare`; `恐慌` (word #6234, en): `panic`; `撒旦` (word #7321, en): `Satan or Shaitan`; `女巫` (word #7659, en): `witch; sorceress`; `吓坏` (word #4922, en): `to be terrified`; `惊吓` (word #9396, en): `to frighten; to horrify; to terrify`
- Example sentences (all 8 matches; note `#1174` uses `body`/`corps` in `en`/`fr` and `cadáver` in `es`):
  - `害怕` (word #793): `别害怕，我在这里。` — en: `Don't be afraid. I'm here.` / fr: `N'aie pas peur, je suis là.` / es: `No tengas miedo, estoy aquí.`
  - `尸体` (word #1174): `警察发现了尸体。` — en: `The police found the body.` / fr: `La police a découvert le corps.` / es: `La policía encontró el cadáver.`
  - `可怕` (word #1348): `这个故事太可怕了！` — en: `This story is so scary!` / fr: `Cette histoire fait vraiment peur !` / es: `¡Qué miedo da esta historia!`
  - `恐怖` (word #1386): `这部电影很恐怖。` — en: `This movie is terrifying.` / fr: `Ce film est terrifiant.` / es: `Esta película es aterradora.`
  - `黑暗` (word #2028): `我害怕黑暗。` — en: `I’m afraid of the dark.` / fr: `J’ai peur du noir.` / es: `Tengo miedo a la oscuridad.`
  - `恐惧` (word #2198): `我能理解你的恐惧。` — en: `I can understand your fear.` / fr: `Je comprends ta peur.` / es: `Entiendo tu miedo.`
  - `地狱` (word #2262): `他相信有地狱。` — en: `He believes there’s a hell.` / fr: `Il croit que l’enfer existe.` / es: `Cree que existe el infierno.`
  - `恶魔` (word #2706): `故事里有一个恶魔。` — en: `There’s a demon in the story.` / fr: `Il y a un démon dans l’histoire.` / es: `Hay un demonio en el cuento.`

Because the deck includes 74 cards covering horror and fear vocabulary (including `恐怖`, `可怕`, `害怕`, `恐惧`, `吸血鬼`, `僵尸`, `恶魔`, `魔鬼`, `噩梦`, `尸体`) and 8 sentences referencing fear of the dark, fear, terrifying movies, scary stories, demons, hell, and a corpse, `horrorOrFearThemes` is declared `INFREQUENT_OR_MILD` consistently with the other vocabulary-driven categories.

### Health or wellness topics

Apple's definition of `healthOrWellnessTopics` covers health, wellness, fitness, mental health, and self-care recommendations. Although Zideck is a language flashcard app, its shipped example sentences include an explicit self-care recommendation and general health/wellness statements:

- `卫生` (word #2233): `大家要注意卫生。` — en: `Everyone should pay attention to hygiene.` / fr: `Tout le monde doit veiller à l’hygiène.` / es: `Todos deben cuidar la higiene.`
- `健康` (word #889): `身体健康很重要。` — en: `Good health is important.` / fr: `Être en bonne santé, c'est important.` / es: `La salud es importante.`
- `心理` (word #1508): `心理健康很重要。` — en: `Mental health is important.` / fr: `La santé mentale est importante.` / es: `La salud mental es importante.`
- `财富` (word #2419): `健康是最大的财富。` — en: `Health is our greatest wealth.` / fr: `La santé est notre plus grande richesse.` / es: `La salud es nuestra mayor riqueza.`
- `增强` (word #2731): `运动能增强力量。` — en: `Exercise can build strength.` / fr: `L’exercice peut augmenter la force physique.` / es: `El ejercicio puede aumentar la fuerza física.`
- `大脑` (word #2810): `大脑需要休息。` — en: `The brain needs rest.` / fr: `Le cerveau a besoin de repos.` / es: `El cerebro necesita descansar.`

Accordingly, `healthOrWellnessTopics` is declared `true`.

## Questionnaire answers (`docs/appstore/app.json`)

App Store Connect API 4.x uses `NONE`, `INFREQUENT_OR_MILD`, and `FREQUENT_OR_INTENSE` for content frequency fields (`INFREQUENT_OR_MILD` corresponds to "Infrequent/Mild" in the questionnaire; App Store Connect returns this canonical spelling on readback). It also includes the November 2026 capability declarations (`sharedLocation`, `datingAndRelationships`, `socialMedia`, `socialMediaAgeRestricted`). Across all seven matched frequency categories, affected entries represent 0.3%–2.8% of the 11,439 flashcards and 0.1%–1.5% of the 2,135 short plain-text learner sentences, with no illustrations or graphic depictions, so `INFREQUENT_OR_MILD` is the truthful answer for each.

| App Store Connect API field | Declared value | Basis |
| --- | --- | --- |
| `profanityOrCrudeHumor` | `INFREQUENT_OR_MILD` | 30 vocabulary cards and 5 trilingual example sentences contain profanity or crude bodily terms (`bastard`, `whore`, `bullshit`, `fuck off`, `Damn it`, `Putain`, `Joder`, `poop`/`caca`, `pee`/`pipi`/`pis`). |
| `sexualContentOrNudity` | `INFREQUENT_OR_MILD` | 64 cards include text-only dictionary definitions for sexual or nudity terms (`pornography`, `sex`, `sexy`, `naked`, `prostitute`, `pervert`, `orgasm`, `striptease`, `nipple`) plus 2 trilingual sentences (`性感`: "She thinks this outfit is sexy."; `变态`: "He’s a pervert."); no images or graphic depictions. |
| `sexualContentGraphicAndNudity` | `NONE` | No graphic sexual content or nudity depictions. |
| `matureOrSuggestiveThemes` | `INFREQUENT_OR_MILD` | 326 cards (2.8% of flashcards) and 33 example sentences (1.5%) reference adult/mature topics Apple lists under this category: war and political strife (`战争` "The war is over.", `爆发` "War broke out suddenly.", `摧毁` "The war destroyed the city.", `进攻` "The enemy began to attack.", `占领` "The enemy occupied the city.", `革命`, `战斗`, `政权`, `奴隶`), real-world crimes, arrests, and unlawful acts (`杀人` "He was arrested for killing someone.", `谋杀`, `绑架`, `抢劫`, `逮捕`, `被捕`, `非法`, `违法`, `炸弹`, `毒品`, `监狱`, `犯罪`, `罪犯`), suicide (`自杀` "He died by suicide."), and suggestive themes (`性感`, `变态`, `色情`, `妓女`, `外遇`), all in plain text. |
| `alcoholTobaccoOrDrugUseOrReferences` | `INFREQUENT_OR_MILD` | 57 vocabulary cards and 5 example sentences reference alcohol, bars, tobacco, or drugs (`beer`, `wine`, `bar`, `alcohol`, `cigarette`, `tobacco`, `cannabis`, `cocaine`, `heroin`, `drugs`). |
| `violenceRealistic` | `INFREQUENT_OR_MILD` | 156 vocabulary cards (1.4%) and 19 example sentences (0.9%) reference real-world violence, combat, attacks, wartime destruction, or explosions (`murder`, `kill`, `suicide`, `kidnap`, `assassinate`, `shoot`, `attack`, `battle`, `explosion`, `bomb`, `violence`, and `摧毁` "The war destroyed the city.") in plain text. |
| `violenceCartoonOrFantasy` | `NONE` | No cartoon or fantasy depictions. |
| `violenceRealisticProlongedGraphicOrSadistic` | `NONE` | Text-only vocabulary and short neutral sentences; no prolonged, graphic, or sadistic violence. |
| `gunsOrOtherWeapons` | `INFREQUENT_OR_MILD` | 97 vocabulary cards (0.8%) and 5 trilingual example sentences (`武器` "They have no weapons.", `开枪` "Don't shoot!", `炸弹` "The police found a bomb.", `子弹` "There are no bullets in the gun.", `武装` "They’re an armed unit.") reference firearms, firing guns, bombs, armed units, or weapons (`gun`, `pistol`, `rifle`, `open fire`, `bomb`, `bullet`, `weapon`, `armed`, `knife`, `sword`, `axe`). |
| `horrorOrFearThemes` | `INFREQUENT_OR_MILD` | 74 vocabulary cards (`恐怖`, `可怕`, `害怕`, `恐惧`, `吸血鬼`, `僵尸`, `恶魔`, `噩梦`, `尸体`) and 8 trilingual sentences (`黑暗` "I’m afraid of the dark.", `害怕`, `恐惧`, `恐怖` "This movie is terrifying.", `可怕` "This story is so scary!", `恶魔`, `地狱`, `尸体`) reference horror or fear themes in plain text. |
| `medicalOrTreatmentInformation` | `NONE` | No medical advice, diagnosis, or treatment information; only ordinary vocabulary (`doctor`, `hospital`, `symptom`). |
| `healthOrWellnessTopics` | `true` | Shipped example sentences include the self-care recommendation on word #2233 (`卫生`: `大家要注意卫生。` — "Everyone should pay attention to hygiene.") as well as general physical/mental health and wellness statements (`健康` #889, `心理` #1508, `财富` #2419, `增强` #2731, `大脑` #2810). |
| `gambling` | `false` | No real-money gambling. |
| `gamblingSimulated` | `NONE` | No simulated gambling mechanics (dictionary words such as `casino` or `poker` are definitions only). |
| `contests` | `NONE` | No contests, competitions, or sweepstakes. |
| `lootBox` | `false` | No loot boxes or randomized purchases. |
| `advertising` | `false` | No ads. |
| `unrestrictedWebAccess` | `false` | Offline app with no embedded web browser. |
| `userGeneratedContent` | `false` | No user-generated content sharing. |
| `messagingAndChat` | `false` | No messaging or chat features. |
| `sharedLocation` | `false` | Offline app; never accesses or shares user location with anyone. |
| `datingAndRelationships` | `false` | Language flashcard app; no dating, relationship matching, or romantic/sexual companion chat. |
| `socialMedia` | `false` | Offline single-user app; no social media features or feeds. |
| `socialMediaAgeRestricted` | `false` | No social media features, so no age-restricted social media capability applies. |
| `parentalControls` | `false` | No built-in parental controls feature. |
| `ageAssurance` | `false` | No age-assurance mechanism. |
| `kidsAgeBand` | Not applicable (omitted) | Not a Made for Kids app; omitted from `docs/appstore/app.json` because App Store Connect omits or returns `null` when inapplicable. |
| `ageRatingOverrideV2` | `NONE` | Use Apple's calculated rating from the truthful answers above. |
| `koreaAgeRatingOverride` | `NONE` | No South Korea rating override. |

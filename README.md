# alp-feature

En Agentics-samlebåndslinje der bygger én ny funktion ad gangen. Linjen skriver først en
plan, og et menneske godkender den, før der bliver skrevet kode.

```
Plan ─▶ ⛩ Plan godkendt ─▶ Byg ─▶ ⛩ Funktion godkendt ─▶ Opdater ─▶ Afslut ─▶ Færdig
 │                          │                                  │ ▲         │
 │                          │                          konflikt▼ │løst     │
 │                          │                                Konflikt      │
 └─────────failure──────────┴──────────failure───────────────────┴─────────┴──▶ Stoppet
```

**Importér:** `https://agentics.dk/import?repo=https://github.com/pksorensen/alp-feature`

| Station | Type | Gør |
|---|---|---|
| **Plan** | agent | Læser kortet, koden og de åbne PR'er. Skriver hvad brugeren får, hvilke valg et menneske skal tage, og hvad der bygges først. Ændrer intet. |
| ⛩ **Plan godkendt** | port | Et ja betyder at planens anbefalinger gælder. «Send back» giver en ny plan. |
| **Byg** | agent | Bygger planens «DENNE DEL» med tests og åbner ét PR med titlen `feat: …`. |
| ⛩ **Funktion godkendt** | port | «Send back» retter det samme PR. |
| **Opdater** | kodetrin | Bringer kortets PR på højde med standardgrenen. Kun en ægte konflikt sender kortet til «Konflikt»; alt andet går videre til «Afslut». |
| **Konflikt** | agent | Merger standardgrenen ind i det samme PR og løser konflikten, så begge sider virker. Ændrer ikke funktionen, så der er ingen ny port. Højst to runder; kræver konflikten en beslutning, stopper den. |
| **Afslut** | kodetrin | Finder kortets eget PR og squash-merger det, når checks er grønne. |
| **Færdig** / **Stoppet** | ingen | Endestationer. |

Hver station skriver sin grund i første linje af kommentaren: `UDFALD: …`.

## Ét kort er ét pull request

Er funktionen større, bygger kortet den første del, og planen lister de næste under «SENERE
DELE». De får hver sit kort, som et menneske opretter. Hver del skal kunne udgives alene,
for det der merges, kommer med i næste udgivelse.

## Projektet skal have

- `gitUrl` på GitHub, og et token fra runneren der må pushe en gren, oprette og merge PR'er.
- Et område der kan testes i containeren (Node 22, .NET LTS, Go) uden en kørende applikation.
- En runner med pks 7.52.0 eller nyere, så «Afslut» får kortets id.

## Sådan finder «Afslut» kortets PR

Grenen er `alp/feature-<de første 8 tegn af kort-id'et>`, den ligger i projektets eget repo,
og PR-beskrivelsen slutter med `<!-- alp-feature kort:<hele id> -->`. Alle tre skal passe.
Der merges med `--match-head-commit`, og beviset er at GitHub bagefter siger `MERGED`.

Portenes id'er begynder med `feature-`, fordi porte deles af alle linjer i et projekt.

Linjen er bygget over [alp-bug-fix](https://github.com/pksorensen/alp-bug-fix). `tools/` er en
kopi med egen gren og markør; en rettelse dér skal også laves her. Stationerne henter
`tools/` herfra ved hver kørsel, men en ændret prompt kræver en ny import.

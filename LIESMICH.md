# Aitsu Itotadori

[English](README.md)

Itotadori ist ein Bash-Werkzeug für die Kommandozeile. Es vergleicht festgeschriebene Composer-Paketversionen über GitLab-Projekte hinweg und durchsucht versionierte Dateien, ohne die Projekte zu klonen. Damit beantwortest du Fragen wie **„Welche unserer Drupal-Websites verwenden noch Token unter 1.16.0, und auf welchen Branches?“**

Mit `--lang de` oder `--lang en` wählst du Deutsch oder Englisch. Ohne Vorgabe verwendet Itotadori die Terminalsprache und fällt auf Englisch zurück. [Spracheinstellungen](docs/setup.md#language)

## Beispielbericht

Welche Projekte führen `drupal/webform` in ihrer Lockdatei, und welche Version stand beim letzten erfolgreichen PROD-Job darin?

```bash
./bin/itotadori scan --view all --stages PROD --package drupal/webform --include-missing
```

Ein Auszug für zwei fiktive Projekte:

| Projekt | Branch oder Stage | Webform-Version in der Lockdatei |
|---|---|---|
| City Portal | Branch `ref` | 6.3.3 |
| City Portal | Stage `PROD` | 6.3.1 |
| City Library | Branch `main` | n/a |

Beim City Portal steht im Branch `ref` bereits 6.3.3. Der letzte erfolgreiche PROD-Job lief auf einem Commit, dessen Lockdatei noch 6.3.1 enthielt. Bei der City Library war die Lockdatei auf `main` lesbar und enthielt keinen Eintrag für Webform (`n/a`).

## Offline ausprobieren

Führe diesen Befehl im Checkout unter macOS oder Ubuntu mit Bash ab 3.2 und jq ab 1.6 aus. Er liest die mitgelieferte Beispieldatei offline, ohne Token und ohne `.env`. [Voraussetzungen und Installation (Englisch)](docs/setup.md#requirements)

```bash
./bin/itotadori scan --file ./tests/fixtures/composer.lock --package drupal/token
```

Die Beispiel-Lockdatei enthält Token **1.15.0** und Drupal Core **10.4.6**. Mit `--package drupal/core` fragst du die Core-Version ab. Über `--file` kannst du deine eigene Lockdatei angeben.

## Eigene GitLab-Projekte prüfen

1. Lege mit `(umask 077; cp -n .env.example .env)` deine persönliche Konfiguration an.
2. Trage in der `.env` die Werte für `GITLAB_URL`, `GITLAB_TOKEN` und `GITLAB_GROUP` ein. Die Gruppe schließt ihre Untergruppen ein. Für einzelne Projekte verwende eine Liste oder einen Katalogpfad in `GITLAB_PROJECTS`. [Konfigurationsbeispiele (Englisch)](docs/setup.md#select-projects)
3. Starte die Paketabfrage im Checkout.

```bash
./bin/itotadori scan --package drupal/token
```

Mit `--view branches` liest du die Lockdatei am Branch-Stand. Mit `--view stages` liest du sie am Commit des letzten erfolgreich abgeschlossenen Deployment-Jobs. `--view all` kombiniert beides. Jeder Branch und jede Stage bekommt eine eigene Zeile pro Paket.

```bash
./bin/itotadori scan --view branches --branches main,release --package 'drupal/token:<1.16.0'
./bin/itotadori scan --view stages --stages PROD --package drupal/token
```

Mit `ITOTADORI_BRANCH_FILTER=main,test,ref` in der `.env` filterst du die wirksame Branchliste jedes Projekts, auch bei eigenen Profilen. Mit `--branches` überschreibst du den Filter für einen einzelnen Scan.

**Für Repositories mit `main` oder `master` genügt der Eintrag `main`** in der Branchliste des Projekts und im Filter. Mit `--branches main` liest Itotadori `main`, wenn der Branch existiert. Fehlt er, verwendet Itotadori automatisch `master`. Bei großgeschriebenen Branchnamen deckt `MAIN` entsprechend `MASTER` ab. Für eine Deployment-Stage trägst du bei `source_branch` den exakten Branch der Pipeline ein, in der ihr Job läuft.

Für einen Gruppenscan setze `GITLAB_GROUP`, lasse `GITLAB_PROJECTS` leer und setze `ITOTADORI_BUILDERS_FILE` auf `./config/builders.json` oder `./config/builders.yml`. Lege diese Datei mit einem der beiden folgenden Beispiele an. Der REF-Job und die zwei alternativen PROD-Jobnamen gelten für die Gruppe und ihre Untergruppen.

```json
{
  "stages": {
    "REF": {"source_branch": "ref", "job": "deploy-preview"},
    "PROD": {"source_branch": "ref", "job": ["deploy-production", "deploy-prod"]}
  }
}
```

```yaml
stages:
  REF: {source_branch: ref, job: deploy-preview}
  PROD:
    source_branch: ref
    job:
      - deploy-production
      - deploy-prod
```

Schreibe `job` pro Stage genau einmal. Gibt es in einem Projekt nur einen der beiden Namen, zählen dessen erfolgreiche Läufe. Kommen nach einer Umbenennung beide Namen in der Historie vor, zählt der zuletzt erfolgreich abgeschlossene Job auf dem Quellbranch. Die Reihenfolge der Liste ist egal.

Ein manueller PROD-Job kann auf dem Branch `ref` laufen. Bis er erfolgreich abgeschlossen ist, kann PROD eine ältere Version als REF anzeigen. `source_branch` ist der Branch der Pipeline, auch wenn PROD keinen eigenen Branch hat. Läuft CI in einem Projekt auf einem eigenen `ci`-Branch, trägst du bei CI `ci` ein. Zieht die Release-Pipeline später auf `main` um, trägst du bei PROD `main` ein.

Mit `"REF": null, "PROD": null` unter `stages` schaltest du beide Stage-Prüfungen ausdrücklich aus. Das geht auch im Profil oder für ein einzelnes Projekt, unabhängig davon, welche Branches du prüfst.

Ohne Projektkatalog verwendet der Scan nur die gemeinsamen Einstellungen. Für Ausnahmen pro Projekt brauchst du die Zuordnung zum GitLab-Pfad im Katalog.

Der Projektkatalog verbindet GitLab-Pfade mit Profilen. Kopiere die Vorlagen mit `cp -n config/examples/*.json config/` und setze `GITLAB_PROJECTS=./config/projects.json`. Passe die Projektpfade sowie die Job- und Branchnamen an deine Repositories an. Das Beispielprofil `EXTERNAL` definiert die Stages CI und TEST. Das Intranet prüft die Branches `main`, `ci` und `test`. Sein CI-Job läuft auf `ci`. Das City Portal prüft `main` (bei fehlendem `main` wird `master` verwendet) und `test`. Sein CI-Job ist ausdrücklich an `master` gebunden. Bei einem reinen PROD-Scan zählt Itotadori solche Projekte als „PROD nicht konfiguriert“ und überspringt sie vor dem GitLab-Zugriff. [Profilbeispiel](config/examples/builders.json) · [Scan-Auswahl (Englisch)](docs/reports.md#branches-and-stages)

**YAML direkt verwenden:** Kopiere alternativ die `.yml`-Vorlagen und setze `GITLAB_PROJECTS=./config/projects.yml`. Das Manifest verweist bereits auf die drei YAML-Begleitdateien. Dafür genügt Python 3 mit PyYAML (Ubuntu-Paket `python3-yaml`) oder Ruby mit Psych und JSON. [Parser prüfen (Englisch)](docs/setup.md#yaml-catalogs)

Mit `--with-csv` exportierst du den Scan als `itotadori.csv` für Excel. Mit `./bin/itotadori find --name 'OpenSans-Regular.ttf'` findest du den regulären Schriftschnitt von Open Sans über alle ausgewählten Projekte hinweg.

## Mit heruntergeladenen Dateien arbeiten

Für wiederholte Auswertungen ergänzt du einen GitLab-Aufruf von `scan`, `find` oder `grep` um `--download`. Der erste Lauf erfasst die benötigten Daten. Weitere Läufe werten diesen Stand ohne Token und ohne Netzwerkanfragen aus. Innerhalb des erfassten Umfangs kannst du Paket, Versionsbedingung, Dateimuster oder Suchtext ändern. Speicherort und Erfassungszeit erscheinen auf stderr.

```bash
./bin/itotadori scan --download --package drupal/token
./bin/itotadori scan --download --package drupal/webform
./bin/itotadori scan --refresh --package drupal/webform
```

Mit `--refresh` prüft Itotadori Projekte, Branches und Deployment-Nachweise erneut und verwendet vorhandene unveränderte Dateien weiter. Erst ein vollständiger Lauf veröffentlicht den aktualisierten Stand. Bei Abbruch oder unvollständigem Abruf bleibt der bisherige Stand verfügbar. Paketscans haben einen eigenen Stand. Datei- und Textsuche teilen sich einen zweiten. `find` erfasst das Verzeichnisinventar. Um Dateiinhalte für Textsuchen zu ergänzen, rufst du `grep --refresh` mit dem gewünschten Pfad und Dateimuster auf. Fehlen Daten für eine lokale Abfrage, meldet Itotadori den fehlenden Abruf und endet mit einem Fehlerstatus.

Für die Erfassung verwendet Itotadori die GitLab-REST-API und benötigt Python 3 mit SQLite. Bei Live-Abfragen gelten die gewohnte API-Auswahl und die Einstellungen für den Lockfile-Cache. Die private Ablage liegt unter `ITOTADORI_CACHE_DIR` (Standard `${XDG_CACHE_HOME:-$HOME/.cache}/itotadori`). Für `path: team/portal` aus der `projects.json` ergibt sich auch bei leerem `GITLAB_GROUP` folgende Struktur:

```text
downloads/gitlab.example.org/team/portal/
  stand-scan.json
  stand-search.json
  commits/<vollständige-Commit-ID>/baum.json
  commits/<vollständige-Commit-ID>/dateien/composer.lock
  commits/<vollständige-Commit-ID>/dateien/web/themes/portal.css
```

Die beiden Standdateien beschreiben die jeweilige Erfassung. In `baum.json` stehen die Dateien der erfassten Verzeichnisse. Die Dateinamen aus dem Repository bleiben erhalten. Einen URL-Pfad der GitLab-Instanz kodiert Itotadori im Instanznamen. Heruntergeladene private Dateien bleiben nach einer Änderung der GitLab-Zugriffsrechte lokal lesbar. Zum Aufräumen kannst du das betreffende Instanzverzeichnis unter `downloads/` entfernen, sobald kein Lauf mehr aktiv ist.

## Anleitungen auf Englisch

- [Einrichtung und Projektkataloge](docs/setup.md) — Voraussetzungen, GitLab-Zugang, Projektlisten und Zuständigkeiten.
- [Paketberichte](docs/reports.md) — Composer-Versionsfilter, Branch- und Stage-Berichte, PROD-Nachweis, JSON, CSV und Exitcodes.
- [Dateien und Inhalte suchen](docs/search.md) — Dateimuster, Textsuche, Größenlimits und Anfragezahlen.
- Mit `./bin/itotadori scan --package drupal/webform --profile --concurrency 4` siehst du die Anfragearten und kannst bis zu vier Projekte parallel prüfen. [Messwerte und Benchmarks (Englisch)](docs/performance.md)
- [GitLab-Diagnose](docs/gitlab.md) — API-Auswahl, Deployment-Verlauf, Cache und Übertragungsstatistik.

[Änderungen](CHANGELOG.md) · [Roadmap](ROADMAP.md)

## Lizenz

[MIT-Lizenz](LICENSE) · [Hinweise zu Drittinhalten (Englisch)](THIRD-PARTY-NOTICES.md)

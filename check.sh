#!/usr/bin/env bash
# Prüft alle Einträge und Systemblätter gegen Frontmatter-Schema, Pflichtabschnitte
# und Links, warnt bei überfälligem Prüfdatum und erzeugt den Index (README.md im Root).
#
# Liegt als Submodule unter tooling/ im Dokumentations-Repository und prüft dessen Root.
# Aufruf: make check. Das Makefile des Repositorys setzt die Konfiguration:
#   ORGANISATIONEN           Organisationsordner in diesem Repository (Pflicht)
#   BEKANNTE_ORGANISATIONEN  zulässige Werte für dient (Standard: ORGANISATIONEN)
#   INDEX_BESCHREIBUNG       erster Satz des Index (Pflicht)
# Exit 1 bei mindestens einem Fehler. Warnungen brechen nicht ab, sie landen im Index.
# Läuft mit Bash 3.2 (macOS) und GNU Bash; braucht yq (https://github.com/mikefarah/yq),
# nutzt iconv, falls vorhanden.

# Die Meldungen verwenden absichtlich deutsche Anführungszeichen.
# shellcheck disable=SC1111

set -euo pipefail
cd "$(dirname "$0")/.."

: "${ORGANISATIONEN:?ORGANISATIONEN fehlt; im Makefile des Repositorys setzen}"
: "${INDEX_BESCHREIBUNG:?INDEX_BESCHREIBUNG fehlt; im Makefile des Repositorys setzen}"

# Native Windows-Builds von make (etwa ezwinports) reichen Werte über die ANSI-Codepage weiter
# und machen aus „Ö“ „Ã–“. Ein so verfälschter Wert ergibt, zurück nach CP1252 kodiert, wieder
# gültiges UTF-8; ein korrekter Wert mit Umlauten in aller Regel nicht und bleibt unverändert.
# Deutsche Umlaute und ß werden repariert, verfälschte Á, Í, Ï, Ð und Ý nicht.
if repariert=$(printf '%s' "$INDEX_BESCHREIBUNG" | iconv -f UTF-8 -t CP1252 2>/dev/null) &&
   printf '%s' "$repariert" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; then
  INDEX_BESCHREIBUNG="$repariert"
fi

# Byteweise sortieren, damit der Index auf jedem Rechner gleich aussieht, unabhängig von der Locale.
sort() { LC_ALL=C command sort "$@"; }

BEKANNTE_ORGANISATIONEN="${BEKANNTE_ORGANISATIONEN:-$ORGANISATIONEN}"
TOOLING_URL="https://github.com/flowsworld/it-dokumentation-tooling/blob/main"
STATUS_WERTE="Aktiv und verifiziert|Teilweise aktiv|Blockiert|Deaktiviert|Veraltet"
FRIST_MONATE_STANDARD=12
FRIST_MONATE_KURZ=3            # für Teilweise aktiv und Blockiert
INDEX="README.md"

H2_EINTRAG="Eckdaten|Zweck|Voraussetzungen|Umgesetzte Änderungen|Betriebsablauf|Verifikation|Fehlerbehebung|Rückbau|Sicherheits- und Datenschutzhinweise|Änderungsverlauf"
H3_EINTRAG="Geprüft|Nicht geprüft"
H2_SYSTEMBLATT="Eckdaten|Zugang|Hinweise|Änderungsverlauf"

command -v yq >/dev/null || { echo "yq fehlt im PATH. Einrichtung: tooling/docs/einrichtung.md (Mike Farah yq v4)" >&2; exit 2; }

if date --version >/dev/null 2>&1; then
  IST_GNU_DATE=1
else
  IST_GNU_DATE=0
fi

fehler=0
warnungen=$(mktemp)
zeilen=$(mktemp)      # TSV: org, system, art, pfad, titel, status, pruefdatum, dient, tags
trap 'rm -f "$warnungen" "$zeilen"' EXIT

fehler() { echo "FEHLER   $1: $2" >&2; fehler=$((fehler + 1)); }
warnung() { echo "WARNUNG  $1: $2" >&2; printf '%s\t%s\n' "$1" "$2" >>"$warnungen"; }

# Datum YYYY-MM-DD validieren; funktioniert mit GNU und BSD date.
datum_gueltig() {
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
  if [ "$IST_GNU_DATE" -eq 1 ]; then
    [ "$(date -d "$1" +%F 2>/dev/null)" = "$1" ]
  else
    [ "$(date -j -f %Y-%m-%d "$1" +%F 2>/dev/null)" = "$1" ]
  fi
}

# Heutiges Datum minus N Monate als YYYY-MM-DD.
frist_datum() {
  if [ "$IST_GNU_DATE" -eq 1 ]; then
    date -d "-$1 months" +%F
  else
    date -v-"$1"m +%F
  fi
}

FRIST_DATUM_STANDARD=$(frist_datum "$FRIST_MONATE_STANDARD")
FRIST_DATUM_KURZ=$(frist_datum "$FRIST_MONATE_KURZ")

# Alle Zeilen der Frontmatter ohne die Trenner; leer, wenn keine vorhanden.
frontmatter() {
  awk 'NR == 1 { if ($0 != "---") exit 1; next } $0 == "---" { exit } { print }' "$1"
}

# Liest Titel, prüft Pflichtüberschriften und Kurzbeschreibung sowie sammelt Markdown-Links in einem awk-Lauf.
# Ausgabe: TITEL:<text>, FEHLER:<text> und LINK:<ziel>.
pruefe_struktur() {
  local datei="$1" art="$2" h2_liste="$3" h3_liste="${4:-}"
  awk -v art="$art" -v h2_liste="$h2_liste" -v h3_liste="$h3_liste" '
    /^```/ { drin = !drin }
    {
      rest = $0
      while (match(rest, /\]\([^)]+\)/)) {
        ziel = substr(rest, RSTART + 2, RLENGTH - 3)
        sub(/ .*$/, "", ziel)
        links[++n_links] = ziel
        rest = substr(rest, RSTART + RLENGTH)
      }
    }
    art == "Eintrag" {
      if (/^# /) {
        h1_roh = 1
      } else if (h1_roh && !nach_h1_geprueft && NF) {
        nach_h1_ok = ($0 ~ /^> \*\*Änderung:\*\*/)
        nach_h1_geprueft = 1
      }
    }
    /^```/ { next }
    drin { next }
    /^# / {
      h1_anzahl++
      if (h1_anzahl == 1) {
        titel = $0
        sub(/^# +/, "", titel)
      }
    }
    /^##+ / {
      ueberschriften[$0]++
    }
    END {
      print "TITEL:" titel
      if (h1_anzahl != 1) {
        print "FEHLER:genau eine Überschrift „# Titel“ erwartet"
      }
      n_h2 = split(h2_liste, h2, "|")
      for (i = 1; i <= n_h2; i++) {
        if (h2[i] == "") continue
        anz = ueberschriften["## " h2[i]] + 0
        if (anz != 1) {
          print "FEHLER:Abschnitt „## " h2[i] "“ muss genau einmal vorkommen, gefunden: " anz
        }
      }
      if (h3_liste != "") {
        n_h3 = split(h3_liste, h3, "|")
        for (i = 1; i <= n_h3; i++) {
          if (h3[i] == "") continue
          anz = ueberschriften["### " h3[i]] + 0
          if (anz != 1) {
            print "FEHLER:Abschnitt „### " h3[i] "“ muss genau einmal vorkommen, gefunden: " anz
          }
        }
      }
      if (art == "Eintrag" && !nach_h1_ok) {
        print "FEHLER:Kurzbeschreibung „> **Änderung:** …“ muss direkt nach dem Titel stehen"
      }
      for (i = 1; i <= n_links; i++) {
        print "LINK:" links[i]
      }
    }
  ' "$datei"
}

pruefe_datei() {
  local datei="$1" art="$2" org="$3" system="$4" systemstatus="${5:-}"
  local fm fm_daten zeile organisation_fm="" system_fm="" status="" pruefdatum="" nachfolger=""
  local dient="" tags="" dient_typ="!!null" tags_typ="!!null" dient_join="" tags_join=""
  local datum_ok=0 frist frist_grenze titel="" verzeichnis ziel h2_liste h3_liste=""
  local -a dient_werte=() tags_werte=()
  local o t
  letzter_status=""

  fm=$(frontmatter "$datei") || { fehler "$datei" "Frontmatter fehlt (Datei muss mit --- beginnen)"; return; }
  if ! fm_daten=$(printf '%s\n' "$fm" | yq -e -r '
    select(. != null and . != false) |
    (
      "organisation=" + (((.organisation // "") | tostring) | sub("\r?\n"; "\\n")),
      "system=" + (((.system // "") | tostring) | sub("\r?\n"; "\\n")),
      "status=" + (((.status // "") | tostring) | sub("\r?\n"; "\\n")),
      "pruefdatum=" + (((.pruefdatum // "") | tostring) | sub("\r?\n"; "\\n")),
      "nachfolger=" + (((.nachfolger // "") | tostring) | sub("\r?\n"; "\\n")),
      "dient_typ=" + ((.dient | type) // "!!null"),
      "dient_join=" + (((.dient | select(type == "!!seq") | join(", ")) // "") | sub("\r?\n"; "\\n")),
      (.dient | select(type == "!!seq") | .[] | "dient=" + (tostring | sub("\r?\n"; "\\n"))),
      "tags_typ=" + ((.tags | type) // "!!null"),
      "tags_join=" + (((.tags | select(type == "!!seq") | join(", ")) // "") | sub("\r?\n"; "\\n")),
      (.tags | select(type == "!!seq") | .[] | "tag=" + (tostring | sub("\r?\n"; "\\n")))
    )
  ' 2>/dev/null); then
    fehler "$datei" "Frontmatter ist kein gültiges YAML"
    return
  fi

  while IFS= read -r zeile; do
    case "$zeile" in
      organisation=*) organisation_fm="${zeile#organisation=}" ;;
      system=*) system_fm="${zeile#system=}" ;;
      status=*) status="${zeile#status=}" ;;
      pruefdatum=*) pruefdatum="${zeile#pruefdatum=}" ;;
      nachfolger=*) nachfolger="${zeile#nachfolger=}" ;;
      dient_typ=*) dient_typ="${zeile#dient_typ=}" ;;
      dient_join=*) dient_join="${zeile#dient_join=}" ;;
      dient=*) dient_werte+=("${zeile#dient=}") ;;
      tags_typ=*) tags_typ="${zeile#tags_typ=}" ;;
      tags_join=*) tags_join="${zeile#tags_join=}" ;;
      tag=*) tags_werte+=("${zeile#tag=}") ;;
    esac
  done <<< "$fm_daten"

  letzter_status="$status"

  [ "$organisation_fm" = "$org" ] || fehler "$datei" "organisation „${organisation_fm}“ passt nicht zum Pfad „${org}“"
  [ "$system_fm" = "$system" ] || fehler "$datei" "system „${system_fm}“ passt nicht zum Pfad „${system}“"
  [[ "$status" =~ ^(${STATUS_WERTE})$ ]] || fehler "$datei" "status „${status}“ ist keiner von: ${STATUS_WERTE//|/, }"
  if datum_gueltig "$pruefdatum"; then
    datum_ok=1
  else
    fehler "$datei" "pruefdatum „${pruefdatum}“ ist kein gültiges Datum YYYY-MM-DD"
  fi

  if [ "$status" = "Veraltet" ]; then
    if [ -z "$nachfolger" ]; then
      fehler "$datei" "Status Veraltet braucht das Feld nachfolger"
    elif [ ! -f "$nachfolger/README.md" ]; then
      fehler "$datei" "nachfolger „${nachfolger}“ existiert nicht"
    fi
  elif [ -n "$nachfolger" ]; then
    fehler "$datei" "nachfolger ist nur bei Status Veraltet erlaubt"
  fi

  case "$dient_typ" in
    '!!null') dient="" ;;
    '!!seq')
      [ "$art" = "Eintrag" ] || fehler "$datei" "dient ist nur bei Einträgen erlaubt"
      dient="$dient_join"
      for o in "${dient_werte[@]+"${dient_werte[@]}"}"; do
        [[ " $BEKANNTE_ORGANISATIONEN " == *" $o "* ]] || fehler "$datei" "dient enthält unbekannte Organisation „${o}“"
      done ;;
    *) fehler "$datei" "dient muss eine Liste sein"; dient="" ;;
  esac

  case "$tags_typ" in
    '!!null') tags="" ;;
    '!!seq')
      tags="$tags_join"
      for t in "${tags_werte[@]+"${tags_werte[@]}"}"; do
        [[ "$t" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || fehler "$datei" "Tag „${t}“ ist nicht kebab-case ASCII"
        if [ "$t" = "$org" ] || [ "$t" = "$system" ]; then
          fehler "$datei" "Tag „${t}“ wiederholt Organisation oder System"
        fi
      done ;;
    *) fehler "$datei" "tags muss eine Liste sein"; tags="" ;;
  esac

  case "$datei" in
    */*) verzeichnis="${datei%/*}" ;;
    *) verzeichnis="." ;;
  esac
  if [ "$art" = "Eintrag" ]; then
    h2_liste="$H2_EINTRAG"
    h3_liste="$H3_EINTRAG"
  else
    h2_liste="$H2_SYSTEMBLATT"
  fi
  while IFS= read -r zeile; do
    case "$zeile" in
      TITEL:*) titel="${zeile#TITEL:}" ;;
      FEHLER:*) fehler "$datei" "${zeile#FEHLER:}" ;;
      LINK:*)
        ziel="${zeile#LINK:}"
        case "$ziel" in http://*|https://*|mailto:*|tel:*|'#'*) continue ;; esac
        ziel="${ziel%%#*}"
        [ -n "$ziel" ] || continue
        [ -e "$verzeichnis/$ziel" ] || fehler "$datei" "Link zeigt ins Leere: $ziel" ;;
    esac
  done < <(pruefe_struktur "$datei" "$art" "$h2_liste" "$h3_liste")

  # Historische Dokumente bleiben validiert, brauchen aber keine erneute Betriebsprüfung.
  if [ "$systemstatus" != "Deaktiviert" ] && [ "$status" != "Deaktiviert" ] &&
     [ "$status" != "Veraltet" ] && [ "$datum_ok" -eq 1 ]; then
    case "$status" in
      "Teilweise aktiv"|"Blockiert")
        frist=$FRIST_MONATE_KURZ
        frist_grenze="$FRIST_DATUM_KURZ" ;;
      *)
        frist=$FRIST_MONATE_STANDARD
        frist_grenze="$FRIST_DATUM_STANDARD" ;;
    esac
    [[ "$pruefdatum" > "$frist_grenze" ]] || warnung "$datei" "Prüfdatum $pruefdatum ist älter als $frist Monate"
  fi

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$org" "$system" "$art" "$datei" "$titel" "$status" "$pruefdatum" "$dient" "$tags" >>"$zeilen"
}

# Alle Systeme und Einträge einsammeln.
for org in $ORGANISATIONEN; do
  [ -d "$org" ] || continue
  for systemdir in "$org"/*/; do
    [ -d "$systemdir" ] || continue
    systemdir="${systemdir%/}"
    system="${systemdir##*/}"
    systemstatus=""
    if [ -f "$systemdir/README.md" ]; then
      pruefe_datei "$systemdir/README.md" "Systemblatt" "$org" "$system"
      systemstatus="$letzter_status"
    else
      fehler "$systemdir" "Systemblatt README.md fehlt"
    fi
    for eintragdir in "$systemdir"/*/; do
      [ -d "$eintragdir" ] || continue
      eintragdir="${eintragdir%/}"
      if [ -f "$eintragdir/README.md" ]; then
        pruefe_datei "$eintragdir/README.md" "Eintrag" "$org" "$system" "$systemstatus"
      else
        fehler "$eintragdir" "Eintrag ohne README.md"
      fi
    done
  done
done

# Index erzeugen.
{
  echo "# IT-Dokumentation"
  echo
  echo "$INDEX_BESCHREIBUNG"
  [ ! -f docs/uebernahme.md ] || echo "Neu hier oder mit der Übernahme betraut? [Hier beginnen](docs/uebernahme.md)."
  echo "Dieser Index wird von \`make check\` aus der Frontmatter erzeugt. Nicht von Hand bearbeiten."
  echo
  # Links ins Tooling zeigen auf GitHub, weil die Weboberfläche Dateien in Submodules nicht öffnet.
  echo "Begriffe: [CONTEXT.md]($TOOLING_URL/CONTEXT.md). Vorlagen: [Eintrag]($TOOLING_URL/templates/eintrag.md), [Systemblatt]($TOOLING_URL/templates/systemblatt.md)."
  echo "Einrichtung für Windows, macOS und Linux: [Arbeitsumgebung einrichten]($TOOLING_URL/docs/einrichtung.md)."

  for org in $ORGANISATIONEN; do
    grep -q "^${org}	" "$zeilen" || continue
    echo
    echo "## $org"
    for gruppe in laufend stillgelegt; do
      systeme=$(awk -F'\t' -v org="$org" -v gruppe="$gruppe" \
        '$1 == org && $3 == "Systemblatt" && (($6 == "Deaktiviert") == (gruppe == "stillgelegt")) { print $2 }' "$zeilen" | sort)
      [ -n "$systeme" ] || continue
      ebene='###'
      status_spalte='Status'
      if [ "$gruppe" = "stillgelegt" ]; then
        ebene='####'
        status_spalte='Damaliger Status'
        echo
        echo "### Stillgelegte Systeme"
        echo
        echo "Die folgenden Einträge dokumentieren den damaligen Stand. Ihre Statuswerte beschreiben keinen heutigen Betrieb."
      fi
      printf '%s\n' "$systeme" |
      while IFS= read -r system; do
        sb=$(awk -F'\t' -v org="$org" -v s="$system" '$1 == org && $2 == s && $3 == "Systemblatt"' "$zeilen")
        echo
        printf '%s [%s](%s)\n\n' "$ebene" "$(printf '%s' "$sb" | cut -f5)" "$(printf '%s' "$sb" | cut -f4)"
        printf 'Status: %s. Geprüft: %s.\n' "$(printf '%s' "$sb" | cut -f6)" "$(printf '%s' "$sb" | cut -f7)"
        # Ohne "| grep -q": Schließt grep die Pipe früh, scheitert awk an SIGPIPE, und pipefail ließe die Tabelle weg.
        eintraege=$(awk -F'\t' -v org="$org" -v s="$system" '$1 == org && $2 == s && $3 == "Eintrag" { printf "| [%s](%s) | %s | %s | %s | %s |\n", $5, $4, $6, $7, $8, $9 }' "$zeilen" | sort)
        if [ -n "$eintraege" ]; then
          echo
          echo "| Eintrag | $status_spalte | Geprüft | Dient | Tags |"
          echo "|---|---|---|---|---|"
          printf '%s\n' "$eintraege"
        fi
      done
    done
  done

  echo
  echo "## Warnungen"
  echo
  if [ -s "$warnungen" ]; then
    # Die Ordnerschleifen folgen der Locale; erst die Sortierung macht die Reihenfolge stabil.
    sort "$warnungen" | awk -F'\t' '{ printf "- [%s](%s): %s\n", $1, $1, $2 }'
  else
    echo "Keine."
  fi

  echo
  echo "## Tags"
  echo
  alle_tags=$(cut -f9 "$zeilen" | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^$' | sort | uniq -c | sort -k2 | awk '{ printf "`%s` (%s), ", $2, $1 }' | sed 's/, $//' || true)
  echo "${alle_tags:-Keine.}"
} >"$INDEX"

anzahl=$(wc -l <"$zeilen" | tr -d ' ')
echo "Geprüft: $anzahl Dateien, Fehler: $fehler, Warnungen: $(wc -l <"$warnungen" | tr -d ' '). Index: $INDEX" >&2
[ "$fehler" -eq 0 ]

#!/bin/bash
# led-locate.sh - Platte im Gehaeuse per LED finden (UGREEN iDX6011 non-Pro)
#
# Markiert einen Schacht, dessen LED daraufhin gelb blinkt, damit man beim
# Ziehen nicht die falsche Platte erwischt. Sechs gleiche QVO sehen von aussen
# schliesslich identisch aus.
#
# Die Markierung wird nicht direkt auf die LED geschrieben, sondern in eine
# Datei gelegt - led-disk.sh liest sie bei jedem Durchlauf und setzt die Farbe.
# Sonst wuerde der Daemon zwei Sekunden spaeter wieder die Aktivitaetsanzeige
# darueberschreiben.
#
# Aufruf:
#   led-locate.sh sda           Platte sda suchen
#   led-locate.sh 3             Schacht 3 markieren
#   led-locate.sh sdb 60        wie oben, aber 60 Minuten statt der 30 Vorgabe
#   led-locate.sh aus           alle Markierungen loeschen (auch: off)
#   led-locate.sh aus 3         nur Schacht 3
#   led-locate.sh status        zeigt, was gerade markiert ist

MARKEN=/run/led-locate
STANDARD_MINUTEN=30

# HCTL-Mapping Schacht -> SCSI-Adresse, identisch zu led-disk.sh.
declare -A hctl_map
hctl_map[1]="2:0:0:0"
hctl_map[2]="3:0:0:0"
hctl_map[3]="4:0:0:0"
hctl_map[4]="5:0:0:0"
hctl_map[5]="0:0:0:0"
hctl_map[6]="1:0:0:0"

schacht_zu_geraet() {
    lsblk -S -n -o NAME,HCTL 2>/dev/null | awk -v h="${hctl_map[$1]}" '$2 == h {print $1}'
}

geraet_zu_schacht() {
    local dev=${1#/dev/} s
    for s in 1 2 3 4 5 6; do
        [ "$(schacht_zu_geraet "$s")" = "$dev" ] && { echo "$s"; return 0; }
    done
    return 1
}

marken_aufraeumen() {
    local jetzt tmp
    jetzt=$(date +%s)
    tmp=$(mktemp)
    [ -f "$MARKEN" ] && awk -v n="$jetzt" '$2 > n' "$MARKEN" > "$tmp"
    mv "$tmp" "$MARKEN"
    chmod 644 "$MARKEN"
}

zeige_status() {
    marken_aufraeumen
    if [ ! -s "$MARKEN" ]; then
        echo "keine Markierung aktiv"
        return
    fi
    printf "%-8s %-8s %-10s %s\n" "SCHACHT" "GERAET" "LAEUFT AB" "SERIENNUMMER"
    while read -r schacht ablauf; do
        dev=$(schacht_zu_geraet "$schacht")
        sn=$(lsblk -n -o SERIAL "/dev/$dev" 2>/dev/null | head -1)
        printf "%-8s %-8s %-10s %s\n" "$schacht" "${dev:-—}" \
               "$(date -d "@$ablauf" +%H:%M)" "${sn:-—}"
    done < "$MARKEN"
}

befehl=${1:-status}

case "$befehl" in
    status)
        zeige_status
        ;;
    aus|off)
        if [ -n "$2" ]; then
            tmp=$(mktemp)
            grep -v "^$2 " "$MARKEN" 2>/dev/null > "$tmp"
            mv "$tmp" "$MARKEN"; chmod 644 "$MARKEN"
            echo "Markierung für Schacht $2 gelöscht"
        else
            : > "$MARKEN"; chmod 644 "$MARKEN"
            echo "alle Markierungen gelöscht"
        fi
        echo "(die LED folgt binnen zwei Sekunden wieder der Plattenaktivität)"
        ;;
    *)
        # Schachtnummer oder Geraetename?
        if [[ "$befehl" =~ ^[1-6]$ ]]; then
            schacht=$befehl
        else
            schacht=$(geraet_zu_schacht "$befehl") || {
                echo "Kein Schacht für '$befehl' gefunden. Vorhanden:" >&2
                lsblk -S -n -o NAME,HCTL,SIZE,MODEL >&2
                exit 1
            }
        fi

        minuten=${2:-$STANDARD_MINUTEN}
        [[ "$minuten" =~ ^[0-9]+$ ]] || { echo "Dauer muss eine Zahl sein" >&2; exit 1; }
        ablauf=$(( $(date +%s) + minuten * 60 ))

        marken_aufraeumen
        tmp=$(mktemp)
        grep -v "^$schacht " "$MARKEN" 2>/dev/null > "$tmp"
        echo "$schacht $ablauf" >> "$tmp"
        mv "$tmp" "$MARKEN"; chmod 644 "$MARKEN"

        dev=$(schacht_zu_geraet "$schacht")
        sn=$(lsblk -n -o SERIAL "/dev/$dev" 2>/dev/null | head -1)
        echo "Schacht $schacht blinkt gelb (Gerät ${dev:-leer}, Seriennummer ${sn:-—})"
        echo "endet um $(date -d "@$ablauf" +%H:%M) — vorher abbrechen mit: $(basename "$0") aus $schacht"
        ;;
esac

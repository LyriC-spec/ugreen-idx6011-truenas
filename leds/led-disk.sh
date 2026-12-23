#!/bin/bash
# led-disk.sh - Platten-LEDs fuer UGREEN iDX6011 (non-Pro)
#
# Zeigt vier Dinge, in dieser Rangfolge:
#   1. Suchmarkierung  gelb blinkend  - von Hand gesetzt ueber led-locate.sh
#   2. Platte vermisst rot langsam    - Schacht war belegt, Geraet ist weg
#   3. Poolfehler      rot            - zpool status meldet Fehler
#   4. Aktivitaet      gruen/blau     - Blinkfrequenz nach Durchsatz
#      leerer Schacht  aus
#
# Gegenstueck zu led-network.sh, nur je Schacht. Laeuft als Daemon, per POSTINIT
# gestartet. Seit es diesen Daemon gibt, fasst led-update.sh die Platten-LEDs
# nicht mehr an - sonst wuerden sich beide ueberschreiben.

SCRIPTPATH=$(dirname "$(readlink -f "$0")")
source "$SCRIPTPATH/ugreen-led-lib.sh"

BRIGHTNESS=64
INTERVAL=2                 # Abtastintervall in Sekunden
ZUSTAND_ALLE=30            # zpool status nur alle 30 Durchlaeufe (= 60 s) lesen

COLOR_OK="0 255 0"         # Gruen - im Pool, keine Fehler
COLOR_ERROR="255 0 0"      # Rot   - Fehler laut zpool status oder Platte weg
COLOR_FREI="0 0 255"       # Blau  - Platte da, aber in keinem Pool
COLOR_LOCATE="255 180 0"   # Gelb  - Suchmarkierung

BLINK_VERMISST="900 300"   # langsam und auffaellig, klar von Aktivitaet zu trennen
# 1 Hz wie in SFF-8489 (IBPI) fuer "Locate" vorgesehen - dasselbe Blinken, das
# LSI- und Intel-Controller an SES-Backplanes zeigen. 500 an, 500 aus.
BLINK_LOCATE="500 500"

MARKEN=/run/led-locate                              # von led-locate.sh gepflegt
BELEGUNG="$SCRIPTPATH/schacht-belegung.txt"         # ueberlebt Neustarts

# Durchsatz-Schwellen in Bytes/s. An SATA-SSDs orientiert: eine 870 QVO liest
# rund 550 MB/s und schreibt dauerhaft 171 MB/s (gemessen am 06.09.2026).
THRESH_IDLE=$((  100 * 1024 ))
THRESH_LOW=$((     5 * 1024 * 1024 ))
THRESH_MED=$((    50 * 1024 * 1024 ))
THRESH_HIGH=$((  150 * 1024 * 1024 ))

PIDFILE=/var/run/led-disk.pid

# HCTL-Mapping Schacht -> SCSI-Adresse. Am 2026-08-01 durch Umstecken einer
# Platte verifiziert: Schacht 1->ata3, 2->ata4, 3->ata5, 4->ata6, 5->ata1, 6->ata2
declare -A hctl_map
hctl_map[disk1]="2:0:0:0"
hctl_map[disk2]="3:0:0:0"
hctl_map[disk3]="4:0:0:0"
hctl_map[disk4]="5:0:0:0"
hctl_map[disk5]="0:0:0:0"
hctl_map[disk6]="1:0:0:0"

LEDS="disk1 disk2 disk3 disk4 disk5 disk6"

if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
    echo "led-disk laeuft bereits (PID $(cat "$PIDFILE"))"
    exit 0
fi
echo $$ > "$PIDFILE"
trap 'rm -f "$PIDFILE"' EXIT

declare -A DEV_VON_LED
declare -A FARBE_VON_LED
declare -A VERMISST
declare -A LETZTE_SEKTOREN
declare -A LETZTE_FARBE
declare -A LETZTE_STUFE

# Merkt sich, welche Kennungen zuletzt in welchem Schacht steckten. Genau das
# braucht man im Defektfall: Faellt eine Platte ganz aus, verschwindet sie aus
# lsblk, und ohne diese Notiz waere nicht mehr feststellbar, welcher Schacht
# betroffen ist - die LED wuerde einfach ausgehen statt zu warnen.
belegung_merken() {
    local led=$1 dev=$2 uuids
    uuids=$(lsblk -n -o PARTUUID "/dev/$dev" 2>/dev/null | grep -v '^$' | tr '\n' ',')
    grep -v "^$led " "$BELEGUNG" 2>/dev/null > "$BELEGUNG.tmp"
    echo "$led $dev ${uuids:-keine}" >> "$BELEGUNG.tmp"
    mv "$BELEGUNG.tmp" "$BELEGUNG"
}

belegung_lesen() {
    grep "^$1 " "$BELEGUNG" 2>/dev/null | head -1
}

zustand_einlesen() {
    local status led hctl dev uuids id zeile farbe alt altdev altuuids u
    status=$(zpool status 2>/dev/null)

    for led in $LEDS; do
        hctl="${hctl_map[$led]}"
        dev=$(lsblk -S -n -o NAME,HCTL 2>/dev/null | awk -v h="$hctl" '$2 == h {print $1}')
        DEV_VON_LED[$led]="$dev"
        VERMISST[$led]=0

        if [ -z "$dev" ]; then
            # Schacht leer - war hier zuletzt eine Platte, die der Pool noch
            # sucht? Dann ist sie ausgefallen und nicht bloss gezogen.
            FARBE_VON_LED[$led]=""
            alt=$(belegung_lesen "$led")
            [ -z "$alt" ] && continue
            altdev=$(echo "$alt" | awk '{print $2}')
            altuuids=$(echo "$alt" | awk '{print $3}' | tr ',' ' ')
            for u in $altuuids $altdev; do
                [ "$u" = "keine" ] && continue
                if echo "$status" | grep -w "$u" | grep -Eq "UNAVAIL|FAULTED|REMOVED|OFFLINE|DEGRADED|cannot"; then
                    VERMISST[$led]=1
                    FARBE_VON_LED[$led]="$COLOR_ERROR"
                    break
                fi
            done
            continue
        fi

        belegung_merken "$led" "$dev"

        farbe="$COLOR_FREI"
        uuids=$(lsblk -n -o PARTUUID "/dev/$dev" 2>/dev/null | grep -v '^$')
        for id in "$dev" "${dev}1" "${dev}2" $uuids; do
            zeile=$(echo "$status" | grep -w "$id")
            [ -z "$zeile" ] && continue
            if echo "$zeile" | grep -Eq "ONLINE[[:space:]]+0[[:space:]]+0[[:space:]]+0"; then
                [ "$farbe" = "$COLOR_FREI" ] && farbe="$COLOR_OK"
            elif echo "$zeile" | grep -Eq "[[:space:]](AVAIL|INUSE)[[:space:]]*$"; then
                # Reserveplatte. Steht seit 07.09.2026 als Hot Spare im Pool und
                # taucht in zpool status ohne Fehlerzaehler auf, nur mit AVAIL.
                # Ohne diesen Zweig faenden wir kein "ONLINE 0 0 0" und wuerden
                # ein gesundes Laufwerk rot melden.
                [ "$farbe" = "$COLOR_FREI" ] && farbe="$COLOR_OK"
            else
                farbe="$COLOR_ERROR"
            fi
        done
        FARBE_VON_LED[$led]="$farbe"
    done
}

# Liest die Suchmarkierungen und wirft abgelaufene weg.
locate_lesen() {
    LOCATE_LEDS=""
    [ -s "$MARKEN" ] || return
    local jetzt schacht ablauf
    jetzt=$(date +%s)
    : > "$MARKEN.tmp"
    while read -r schacht ablauf; do
        [ -z "$schacht" ] && continue
        if [ "$ablauf" -gt "$jetzt" ] 2>/dev/null; then
            LOCATE_LEDS="$LOCATE_LEDS disk$schacht"
            echo "$schacht $ablauf" >> "$MARKEN.tmp"
        fi
    done < "$MARKEN"
    mv "$MARKEN.tmp" "$MARKEN"
    chmod 644 "$MARKEN" 2>/dev/null
}

sektoren_lesen() {
    [ -r "/sys/block/$1/stat" ] || { echo 0; return; }
    awk '{print $3 + $7}' "/sys/block/$1/stat" 2>/dev/null || echo 0
}

stufe_von_rate() {
    local bps=$1
    if   [ "$bps" -lt "$THRESH_IDLE" ]; then echo 0
    elif [ "$bps" -lt "$THRESH_LOW"  ]; then echo 1
    elif [ "$bps" -lt "$THRESH_MED"  ]; then echo 2
    elif [ "$bps" -lt "$THRESH_HIGH" ]; then echo 3
    else echo 4
    fi
}

blinkzeiten() {
    case $1 in
        0) return 1 ;;
        1) echo "500 500" ;;
        2) echo "250 250" ;;
        3) echo "120 120" ;;
        4) echo "60 60"   ;;
    esac
}

runde=0
for led in $LEDS; do
    LETZTE_FARBE[$led]="__init__"
    LETZTE_STUFE[$led]="__init__"
done

while true; do
    [ $(( runde % ZUSTAND_ALLE )) -eq 0 ] && zustand_einlesen
    runde=$(( runde + 1 ))
    locate_lesen

    for led in $LEDS; do
        dev="${DEV_VON_LED[$led]}"

        # 1. Suchmarkierung hat Vorrang vor allem anderen
        if [[ " $LOCATE_LEDS " == *" $led "* ]]; then
            if [ "${LETZTE_FARBE[$led]}" != "locate" ]; then
                led_set "$led" $COLOR_LOCATE $BRIGHTNESS
                led_blink "$led" $BLINK_LOCATE
                LETZTE_FARBE[$led]="locate"
                LETZTE_STUFE[$led]="__init__"
            fi
            continue
        fi

        # 2. Platte vermisst - war belegt, Geraet weg, Pool meldet Fehler
        if [ "${VERMISST[$led]}" = "1" ]; then
            if [ "${LETZTE_FARBE[$led]}" != "vermisst" ]; then
                led_set "$led" $COLOR_ERROR $BRIGHTNESS
                led_blink "$led" $BLINK_VERMISST
                LETZTE_FARBE[$led]="vermisst"
                LETZTE_STUFE[$led]="__init__"
            fi
            continue
        fi

        # 3. Schacht wirklich leer
        if [ -z "$dev" ]; then
            if [ "${LETZTE_FARBE[$led]}" != "leer" ]; then
                led_off "$led"
                LETZTE_FARBE[$led]="leer"
                LETZTE_STUFE[$led]="__init__"
            fi
            LETZTE_SEKTOREN[$led]=""
            continue
        fi

        # 4. Aktivitaet
        jetzt=$(sektoren_lesen "$dev")
        vorher="${LETZTE_SEKTOREN[$led]}"
        if [ -n "$vorher" ] && [ "$jetzt" -ge "$vorher" ] 2>/dev/null; then
            rate=$(( (jetzt - vorher) * 512 / INTERVAL ))
        else
            rate=0
        fi
        LETZTE_SEKTOREN[$led]=$jetzt

        farbe="${FARBE_VON_LED[$led]}"
        stufe=$(stufe_von_rate "$rate")

        # Nur bei Aenderung auf den Bus schreiben - er wird mit led-network.sh
        # und led-update.sh geteilt.
        if [ "$farbe" != "${LETZTE_FARBE[$led]}" ] || [ "$stufe" != "${LETZTE_STUFE[$led]}" ]; then
            if args=$(blinkzeiten "$stufe"); then
                led_set "$led" $farbe $BRIGHTNESS
                led_blink "$led" $args
            else
                led_set_steady "$led" $farbe $BRIGHTNESS
            fi
            LETZTE_FARBE[$led]="$farbe"
            LETZTE_STUFE[$led]="$stufe"
        fi
    done

    sleep "$INTERVAL"
done

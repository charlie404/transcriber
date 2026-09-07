#!/bin/bash
# Relève l'état de l'interface pendant qu'elle paraît figée.
#
# Un gel se juge mal à l'œil : « la liste ne répond pas » recouvre trois causes qui se
# corrigent différemment, et que seule la mesure sépare. Le fil principal est-il bloqué
# (latence des requêtes d'accessibilité, servies par lui) ? L'application a-t-elle
# seulement perdu le premier plan, auquel cas le premier clic ne fait que la réactiver ?
# Ou une fenêtre invisible capte-t-elle les événements ?
#
# À lancer pendant le défaut, sans rien toucher d'autre :
#   Scripts/probe_ui.sh
set -euo pipefail

PID=$(pgrep -f "/Applications/Transcriber.app/Contents/MacOS/Transcriber" | head -1 || true)
if [ -z "$PID" ]; then
    echo "Transcriber ne tourne pas (la copie de /Applications)." >&2
    exit 1
fi

REPORT="${TMPDIR:-/tmp}/transcriber-ui-$(date +%Y%m%d-%H%M%S).txt"
exec > >(tee "$REPORT") 2>&1

echo "== Relevé du $(date '+%d/%m/%Y %H:%M:%S'), processus $PID =="
echo
echo "-- Processeur et fils --"
ps -o %cpu=,time=,state= -p "$PID"

echo
echo "-- Application au premier plan --"
osascript -e 'tell application "System Events" to return name of first process whose frontmost is true'

echo
echo "-- Latence du fil principal --"
# Ces requêtes sont servies par le fil principal de l'application : leur temps de réponse
# mesure son blocage, ce que « ça rame » ne dit pas.
for i in 1 2 3 4 5; do
    START=$(python3 -c 'import time; print(time.time())')
    COUNT=$(osascript -e 'tell application "System Events" to tell process "Transcriber" to return count of windows' 2>&1 || echo "erreur")
    END=$(python3 -c 'import time; print(time.time())')
    python3 -c "print(f'  essai $i : $COUNT fenêtre(s) en {($END - $START):.2f} s')"
done

echo
# « focus=false » sur la fenêtre principale n'est pas un signe de gel : mesuré, il reste
# faux alors que les clics passent normalement. Ne rien en conclure.
echo "-- Fenêtres et feuilles --"
osascript <<'AS' || true
tell application "System Events"
  tell process "Transcriber"
    set out to {}
    repeat with w in windows
      set end of out to ("  " & (name of w as text) ¬
        & " | feuilles=" & (count of sheets of w) ¬
        & " | modale=" & (value of attribute "AXModal" of w as text) ¬
        & " | focus=" & (value of attribute "AXFocused" of w as text))
    end repeat
    return out
  end tell
end tell
AS

echo
echo "-- Ce que fait le fil principal --"
# Une pile prise de l'extérieur nomme la fonction en cause en quelques secondes, là où la
# relecture du code cherche longtemps.
sample "$PID" 3 -file /dev/stdout 2>/dev/null | sed -n '/Call graph/,/Binary Images/p' | head -60

echo
echo "Relevé écrit dans $REPORT"

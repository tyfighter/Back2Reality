#!/bin/sh
# cwait.sh TAG OFFSET REGEX - wait until a console line (CRs removed) after byte OFFSET of
# build/run/drive_console_TAG.txt matches the extended REGEX (or PANIC appears), then print that part
# of the transcript, with inst's progress percentages squeezed out.
f=build/run/drive_console_$1.txt
until tail -c +$(($2 + 1)) $f | tr -d '\r' | grep -aqE "$3|PANIC"; do sleep 5; done
sleep 2
tail -c +$(($2 + 1)) $f | tr -d '\r' | sed -E 's/( +[0-9]+%)+/ /g'

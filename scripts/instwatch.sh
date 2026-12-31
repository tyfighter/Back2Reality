#!/bin/sh
# instwatch.sh TAG - while an interactive inst runs: answer an Error/Interrupt menu with
# "continue" (logging the error), and stop at the end of the install or at a panic.
f=build/run/drive_console_$1.txt
while true; do
	t=`tail -c 400 $f | tr -d '\r\010'`
	case "$t" in
	*"Installations and removals were successful"*|*PANIC*) echo "END"; tail -c 1500 $f | tr -d '\r\010' | tail -15; exit 0;;
	*"Interrupt> ") echo "ERROR-MENU at `date +%H:%M`:"; tail -c 1200 $f | tr -d '\r\010' | grep -i -B2 -A2 error | head -8
	                echo "sendline continue" >> build/run/ctl_$1.txt.now; sleep 20;;
	*"Inst> ") echo "BACK AT Inst>"; tail -c 1500 $f | tr -d '\r\010' | tail -15; exit 0;;
	esac
	sleep 15
done

;
; nettest.asm - the machine's Ethernet on the computer's network (host/net.asm) without a network, as a
; DLL, for test/nettest.py, which plays Windows with its adapters, Npcap, the time and the board
; (build.ps1 -Test)
;
;  The module is a part of this file; the functions that it calls are the test's (theirs.inc), Npcap's too:
;  g_pcap has their addresses, in the order of their names here, for the test's GetProcAddress.
;
%include "theirs.inc"

default rel
bits 64

global g_pcap

THEIRS pcap_create, pcap_set_snaplen, pcap_set_promisc, pcap_set_timeout, pcap_set_immediate_mode
THEIRS pcap_set_buffer_size, pcap_activate, pcap_geterr, pcap_setfilter, pcap_freecode, pcap_sendpacket
THEIRS pcap_next_ex, pcap_lib_version, pcap_close
STACKED pcap_compile, GetAdaptersAddresses
THEIRS log_str, log_dec, log_hex8, log_hex32, log_hex64, log_char, log_nl, log_flush
THEIRS GetSystemDirectoryA, LoadLibraryExA, LoadLibraryA, GetProcAddress, CreateEventA, SetEvent
THEIRS WaitForSingleObject, Sleep, GetTickCount64, QueryUnbiasedInterruptTime, os_thread, os_valloc, os_vfree
STACKED WideCharToMultiByte
THEIRS_END

section .data
align 8, db 0
g_pcap:
  dq pcap_create, pcap_set_snaplen, pcap_set_promisc, pcap_set_timeout, pcap_set_immediate_mode
  dq pcap_set_buffer_size, pcap_activate, pcap_geterr, pcap_setfilter, pcap_freecode, pcap_sendpacket
  dq pcap_next_ex, pcap_lib_version, pcap_close, pcap_compile, GetAdaptersAddresses

%include "net.asm"

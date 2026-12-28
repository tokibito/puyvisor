// /init of the test guest: waits 3 seconds and powers the machine off
.globl _start
_start:
    adr x0, wait
    mov x1, #0
    mov x8, #101            // nanosleep
    svc #0
    movz x0, #0xdead
    movk x0, #0xfee1, lsl #16
    movz x1, #0x1969
    movk x1, #0x2812, lsl #16
    movz x2, #0xfedc
    movk x2, #0x4321, lsl #16
    mov x3, #0
    mov x8, #142            // reboot(POWER_OFF)
    svc #0
1:  b 1b
.balign 8
wait: .quad 3, 0

    .section .text
    .global _start
_start:
    ldr x0, =0x80000000
    ldr x1, =0x47494e4b
    str x1, [x0]
    adr x1, msg
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x18
    hlt #0xf000
1:  b 1b
    .balign 8
exit_block:
    .quad 0x20026, 0
    .section .rodata
msg:
    .asciz "GINKGO-QEMU: bare-metal boot OK\n"

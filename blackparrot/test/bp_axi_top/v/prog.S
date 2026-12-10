# The program both BlackParrot tops run (testbench.sv): RV64I, machine mode,
# no traps, linked at the DRAM base 0x8000_0000.
#   1. prints "BlackParrot\n" on the host's putchar
#   2. reads a word from the host's getchar and writes it to putint
#   3. writes LINES 64-byte lines STRIDE apart (one L2 set and one L1 set,
#      more lines than either has ways, so dirty lines go back to memory),
#      each doubleword its own address ^ MAGIC, then reads them all back
#   4. writes 0 to finish if every doubleword read back right, else 1
# After editing, regenerate prog.svh with prog.sh (needs a RISC-V toolchain).

  .equ GETCHAR, 0x00100000
  .equ PUTCHAR, 0x00101000
  .equ FINISH,  0x00102000
  .equ PUTINT,  0x00105000
  .equ REGION,  0x80100200    # L2 set 8, away from the program's lines
  .equ STRIDE,  0x4000        # 256 L2 sets x 64 bytes (a multiple of the L1's 4 KiB)
  .equ LINES,   16            # L1 has 8 ways, L2 4
  .equ MAGIC,   0x5a5aa5a5

  .text
  .globl _start
_start:
  li    s0, PUTCHAR
  la    s1, msg
1:lbu   t0, 0(s1)
  beqz  t0, 2f
  sb    t0, 0(s0)
  addi  s1, s1, 1
  j     1b

2:li    t0, GETCHAR
  lw    t1, 0(t0)
  li    t0, PUTINT
  sw    t1, 0(t0)

  li    s2, REGION
  li    s3, LINES
  li    s4, STRIDE
  li    s5, MAGIC
  mv    t0, s2
  mv    t1, s3
3:li    t2, 8
  mv    t3, t0
4:xor   t4, t3, s5
  sd    t4, 0(t3)
  addi  t3, t3, 8
  addi  t2, t2, -1
  bnez  t2, 4b
  add   t0, t0, s4
  addi  t1, t1, -1
  bnez  t1, 3b

  mv    t0, s2
  mv    t1, s3
5:li    t2, 8
  mv    t3, t0
6:ld    t4, 0(t3)
  xor   t5, t3, s5
  bne   t4, t5, fail
  addi  t3, t3, 8
  addi  t2, t2, -1
  bnez  t2, 6b
  add   t0, t0, s4
  addi  t1, t1, -1
  bnez  t1, 5b

  li    t0, FINISH
  sw    zero, 0(t0)
7:j     7b

fail:
  li    t0, FINISH
  li    t1, 1
  sw    t1, 0(t0)
8:j     8b

msg:
  .asciz "BlackParrot\n"

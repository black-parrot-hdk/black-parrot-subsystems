# The program bp_axi4_top runs (testbench.sv): RV64I, machine mode, no
# traps, linked at the DRAM base 0x8000_0000.
#   1. prints "BlackParrot\n" on the host's putchar
#   2. reads a word from the host's getchar and writes it to putint
#   3. narrow I/O on the host's scratch page (m_axi): writes D0 with sd and
#      reads it back with lbu/lhu/lwu at every offset (and lb/lh/lw, signed,
#      at the top); then fills three doublewords with sb, sh and sw at every
#      offset and reads each back with ld
#   4. writes LINES 64-byte lines STRIDE apart (more than the L2 has ways,
#      so dirty lines go back to memory over m01_axi), each doubleword its
#      own address ^ MAGIC, then reads them all back
#   5. writes the result to finish: 0 if everything read back right, 2 if a
#      narrow I/O value was wrong, 1 if a line was
# After editing, regenerate prog.svh with prog.sh (needs a RISC-V toolchain).

  .equ GETCHAR, 0x00100000
  .equ PUTCHAR, 0x00101000
  .equ FINISH,  0x00102000
  .equ PUTINT,  0x00105000
  .equ SCRATCH, 0x00108000    # host page none of BlackParrot's devices use
  .equ D0,      0x8877665544332211
  .equ REGION,  0x80100200    # away from the program's lines
  .equ STRIDE,  0x2000        # a multiple of the L1's 1 KiB and the L2's 8 KiB
  .equ LINES,   16            # L1 is direct-mapped, L2 has 8 ways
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

  #### 3. narrow I/O ####
  li    s0, SCRATCH
  li    s1, D0
  sd    s1, 0(s0)

  # lbu at offsets 0..7: (D0 >> 8k) & 0xff
  li    t0, 0                 # offset
10:add  t1, s0, t0
  lbu   t2, 0(t1)
  slli  t3, t0, 3
  srl   t3, s1, t3
  andi  t3, t3, 0xff
  bne   t2, t3, nfail
  addi  t0, t0, 1
  li    t4, 8
  blt   t0, t4, 10b

  # lhu at offsets 0, 2, 4, 6: (D0 >> 8k) & 0xffff
  li    t0, 0
11:add  t1, s0, t0
  lhu   t2, 0(t1)
  slli  t3, t0, 3
  srl   t3, s1, t3
  slli  t3, t3, 48
  srli  t3, t3, 48
  bne   t2, t3, nfail
  addi  t0, t0, 2
  li    t4, 8
  blt   t0, t4, 11b

  # lwu at offsets 0, 4: (D0 >> 8k) & 0xffff_ffff
  li    t0, 0
12:add  t1, s0, t0
  lwu   t2, 0(t1)
  slli  t3, t0, 3
  srl   t3, s1, t3
  slli  t3, t3, 32
  srli  t3, t3, 32
  bne   t2, t3, nfail
  addi  t0, t0, 4
  li    t4, 8
  blt   t0, t4, 12b

  # signed loads of the top byte, half and word: D0 >> 56, >> 48, >> 32, sign-extended
  lb    t2, 7(s0)
  srai  t3, s1, 56
  bne   t2, t3, nfail
  lh    t2, 6(s0)
  srai  t3, s1, 48
  bne   t2, t3, nfail
  lw    t2, 4(s0)
  srai  t3, s1, 32
  bne   t2, t3, nfail

  # sb 0xa0+k at SCRATCH+8+k; expect 0xa7a6_a5a4_a3a2_a1a0
  li    t0, 0
  li    t5, 0                 # expected doubleword
13:add  t1, s0, t0
  addi  t2, t0, 0xa0
  sb    t2, 8(t1)
  slli  t3, t0, 3
  sll   t3, t2, t3
  or    t5, t5, t3
  addi  t0, t0, 1
  li    t4, 8
  blt   t0, t4, 13b
  ld    t2, 8(s0)
  bne   t2, t5, nfail

  # sh 0xb0b0+k at SCRATCH+16+2k
  li    t0, 0
  li    t5, 0
  li    t6, 0xb0b0
14:add  t1, s0, t0
  srli  t2, t0, 1
  add   t2, t2, t6
  sh    t2, 16(t1)
  slli  t3, t0, 3
  sll   t3, t2, t3
  or    t5, t5, t3
  addi  t0, t0, 2
  li    t4, 8
  blt   t0, t4, 14b
  ld    t2, 16(s0)
  bne   t2, t5, nfail

  # sw 0xc0c1c2c3 at SCRATCH+24, 0xd0d1d2d3 at SCRATCH+28
  li    t2, 0xc0c1c2c3
  sw    t2, 24(s0)
  li    t3, 0xd0d1d2d3
  sw    t3, 28(s0)
  slli  t2, t2, 32
  srli  t2, t2, 32
  slli  t3, t3, 32
  or    t5, t3, t2
  ld    t2, 24(s0)
  bne   t2, t5, nfail

  #### 4. lines ####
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

nfail:
  li    t0, FINISH
  li    t1, 2
  sw    t1, 0(t0)
9:j     9b

msg:
  .asciz "BlackParrot\n"

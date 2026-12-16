# The program bp_piton_tile runs (testbench.sv): RV64IA, machine mode. The
# tile boots at 0x1_0000, below the DRAM base, so that fetch is uncached;
# .boot jumps to the rest, linked at the DRAM base 0x8000_0000 (cached).
#   1. prints "BlackParrot\n" with byte stores to PUTCHAR, then writes mhartid
#      to PUTINT
#   2. reads the dword the testbench put at UCDATA with uncached loads of
#      every size, then writes and reads back an uncached dword and halfword
#   3. writes LINES 16-byte lines STRIDE apart (one D$ set, more lines than it
#      has ways), each dword its own address ^ MAGIC, then a byte, a halfword
#      and a word into each line, and reads them all back. The D$ writes
#      through and doesn't allocate on a store, so these reads miss and see
#      what the L1.5 holds. Then a store that hits, read back from the D$ and
#      again after the line is evicted
#   4. runs every AMO and LR/SC (an SC that succeeds, and one that fails
#      because a store came between it and its LR), checking the values
#      returned and the values left in memory
#   5. for each interrupt pin, writes its cause to IRQ and waits; the
#      testbench raises the pin, and the handler checks mcause, writes it to
#      IRQ_ACK and waits for the testbench to drop the pin
#   6. four invalidation rounds: caches a line, writes the round to SYNC and
#      spins until the testbench's change to that line shows. Rounds 1 and 2
#      reload DSYNC (in the D$), rounds 3 and 4 call getval (in the I$); the
#      testbench changes memory, then invalidates the line: one way in rounds
#      1 and 3, all ways in 2 and 4. Without the invalidation the spin never
#      ends
#   7. writes 0 to FINISH, or on a failed check that check's number (CHECK
#      counts them in s11), or 0xbad0000 + mcause on an unexpected trap
#      (_start sets mtvec first, so this covers every step)
# After editing, regenerate prog.svh with prog.sh (needs a RISC-V toolchain).

  .equ UCDATA,  0x00100000
  .equ PUTCHAR, 0x00101000
  .equ FINISH,  0x00102000
  .equ IRQ,     0x00103000
  .equ IRQ_ACK, 0x00103008
  .equ SYNC,    0x00104000
  .equ PUTINT,  0x00105000
  .equ REGION,  0x80100100    # D$ set 16, away from the program's lines
  .equ STRIDE,  0x1000        # 256 D$ sets x 16 bytes
  .equ LINES,   4             # the D$ has 2 ways
  .equ MAGIC,   0x5a5aa5a5
  .equ ATOM,    0x80200000
  .equ DSYNC,   0x80300840    # address bit 11 set: the D$ PCE splits its sets on it

  .macro CHECK r, v
  addi  s11, s11, 1
  li    t6, \v
  bne   \r, t6, fail
  .endm

  .section .boot, "ax"
boot:
  li    t0, 0x80000000
  jr    t0

  .text
  .globl _start
_start:
  li    s11, 0
  la    t0, trap
  csrw  mtvec, t0

# 1. putchar, mhartid
  li    s0, PUTCHAR
  la    s1, msg
1:lbu   t0, 0(s1)
  beqz  t0, 2f
  sb    t0, 0(s0)
  addi  s1, s1, 1
  j     1b
2:csrr  t0, mhartid
  li    t1, PUTINT
  sw    t0, 0(t1)

# 2. uncached loads and stores
  li    s0, UCDATA
  ld    t0, 0(s0)
  CHECK t0, 0x0123456789abcdef
  lw    t0, 4(s0)
  CHECK t0, 0x01234567
  lw    t0, 0(s0)
  CHECK t0, 0xffffffff89abcdef
  lwu   t0, 0(s0)
  CHECK t0, 0x89abcdef
  lh    t0, 2(s0)
  CHECK t0, 0xffffffffffff89ab
  lhu   t0, 6(s0)
  CHECK t0, 0x0123
  lb    t0, 1(s0)
  CHECK t0, 0xffffffffffffffcd
  lbu   t0, 7(s0)
  CHECK t0, 0x01
  li    t1, 0xfedcba9876543210
  sd    t1, 8(s0)
  ld    t0, 8(s0)
  CHECK t0, 0xfedcba9876543210
  li    t1, 0x7e57
  sh    t1, 18(s0)
  lhu   t0, 18(s0)
  CHECK t0, 0x7e57

# 3. lines in one D$ set
  li    s2, REGION
  li    s3, LINES
  li    s4, STRIDE
  li    s5, MAGIC
  mv    t0, s2
  mv    t1, s3
3:xor   t2, t0, s5
  sd    t2, 0(t0)
  addi  t3, t0, 8
  xor   t2, t3, s5
  sd    t2, 8(t0)
  li    t2, 0xa5
  sb    t2, 1(t0)
  li    t2, 0xbeef
  sh    t2, 2(t0)
  li    t2, 0x12345678
  sw    t2, 12(t0)
  add   t0, t0, s4
  addi  t1, t1, -1
  bnez  t1, 3b

  addi  s11, s11, 1
  mv    t0, s2
  mv    t1, s3
4:xor   t2, t0, s5
  li    t3, 0xffffffff000000ff
  and   t2, t2, t3
  li    t3, 0xbeefa500
  or    t2, t2, t3
  ld    t4, 0(t0)
  bne   t4, t2, fail
  addi  t3, t0, 8
  xor   t2, t3, s5
  slli  t2, t2, 32
  srli  t2, t2, 32
  li    t3, 0x1234567800000000
  or    t2, t2, t3
  ld    t4, 8(t0)
  bne   t4, t2, fail
  add   t0, t0, s4
  addi  t1, t1, -1
  bnez  t1, 4b

  # The last line is in the D$ now: a store hits it, then reads come from the
  # D$, and after two other lines evict it, from the L1.5
  sub   t0, t0, s4
  li    t2, 0x3c
  sb    t2, 0(t0)
  lbu   t4, 0(t0)
  CHECK t4, 0x3c
  ld    t4, 0(s2)
  add   t3, s2, s4
  ld    t4, 0(t3)
  lbu   t4, 0(t0)
  CHECK t4, 0x3c

# 4. AMOs, LR/SC
  li    s0, ATOM
  li    t0, 5
  sd    t0, 0(s0)
  li    t1, 7
  amoadd.d t2, t1, (s0)
  CHECK t2, 5
  ld    t2, 0(s0)
  CHECK t2, 12
  li    t1, 0x0f
  amoand.d t2, t1, (s0)
  CHECK t2, 12
  li    t1, 0x30
  amoor.d t2, t1, (s0)
  CHECK t2, 12
  li    t1, 0xff
  amoxor.d t2, t1, (s0)
  CHECK t2, 0x3c
  li    t1, -1
  amomax.d t2, t1, (s0)
  CHECK t2, 0xc3
  amomaxu.d t2, t1, (s0)
  CHECK t2, 0xc3
  li    t1, 3
  amomin.d t2, t1, (s0)
  CHECK t2, -1
  amominu.d t2, t1, (s0)
  CHECK t2, -1
  li    t1, 9
  amoswap.d t2, t1, (s0)
  CHECK t2, 3
  ld    t2, 0(s0)
  CHECK t2, 9

  # Word AMOs on the low word of a dword: results sign-extend, and the high
  # word stays
  addi  s1, s0, 8
  li    t0, 0x123456787fffffff
  sd    t0, 0(s1)
  li    t1, 1
  amoadd.w t2, t1, (s1)
  CHECK t2, 0x7fffffff
  lw    t2, 0(s1)
  CHECK t2, 0xffffffff80000000
  amomin.w t2, t1, (s1)
  CHECK t2, 0xffffffff80000000
  amominu.w t2, t1, (s1)
  CHECK t2, 0xffffffff80000000
  li    t1, -1
  amomax.w t2, t1, (s1)
  CHECK t2, 1
  amomaxu.w t2, t1, (s1)
  CHECK t2, 1
  li    t1, 5
  amoswap.w t2, t1, (s1)
  CHECK t2, -1
  li    t1, 0x10
  amoor.w t2, t1, (s1)
  CHECK t2, 5
  li    t1, 0x1c
  amoand.w t2, t1, (s1)
  CHECK t2, 0x15
  li    t1, 0x07
  amoxor.w t2, t1, (s1)
  CHECK t2, 0x14
  ld    t2, 0(s1)
  CHECK t2, 0x1234567800000013

  addi  s1, s0, 16
  li    t0, 100
  sd    t0, 0(s1)
  lr.d  t2, (s1)
  CHECK t2, 100
  li    t1, 42
  sc.d  t2, t1, (s1)
  CHECK t2, 0
  ld    t2, 0(s1)
  CHECK t2, 42
  lr.d  t2, (s1)
  CHECK t2, 42
  li    t3, 77
  sd    t3, 0(s1)
  sc.d  t2, t1, (s1)
  CHECK t2, 1
  ld    t2, 0(s1)
  CHECK t2, 77

  # LR.W at offset 4 of its line
  addi  s1, s0, 36
  li    t0, 0x80000001
  sw    t0, 0(s1)
  lr.w  t2, (s1)
  CHECK t2, 0xffffffff80000001
  li    t1, 2
  sc.w  t2, t1, (s1)
  CHECK t2, 0
  lw    t2, 0(s1)
  CHECK t2, 2

# 5. interrupts: mstatus.MIE stays clear until the pin is up, so the wfi
#    can't miss the interrupt
  li    t0, (1 << 3) | (1 << 7) | (1 << 9) | (1 << 11)
  csrw  mie, t0
  la    s6, causes
  li    s7, 4
5:lbu   s10, 0(s6)
  li    s9, 0
  li    t0, IRQ
  sw    s10, 0(t0)
  wfi
  csrsi mstatus, 8
6:beqz  s9, 6b
  csrci mstatus, 8
  addi  s6, s6, 1
  addi  s7, s7, -1
  bnez  s7, 5b

# 6. invalidations
  li    s0, DSYNC
  li    s1, SYNC
  li    s2, 1
  addi  s11, s11, 1
7:ld    t0, 0(s0)
  addi  t2, s2, -1
  bne   t0, t2, fail
  sd    s2, 0(s1)
8:ld    t0, 0(s0)
  bne   t0, s2, 8b
  addi  s2, s2, 1
  li    t1, 3
  bne   s2, t1, 7b

  addi  s11, s11, 1
9:call  getval
  addi  t2, s2, -3
  bne   a0, t2, fail
  sd    s2, 0(s1)
10:call getval
  addi  t2, s2, -2
  bne   a0, t2, 10b
  addi  s2, s2, 1
  li    t1, 5
  bne   s2, t1, 9b

# 7. finish
  li    t0, FINISH
  sd    zero, 0(t0)
11:j    11b

fail:
  li    t0, FINISH
  sd    s11, 0(t0)
12:j    12b

  .balign 4
trap:
  csrr  t0, mcause
  li    t1, 1
  slli  t1, t1, 63
  or    t1, t1, s10
  beq   t0, t1, 13f
  li    s11, 0xbad0000
  add   s11, s11, t0
  j     fail
13:li   t1, IRQ_ACK
  sw    s10, 0(t1)
  li    t1, 1
  sll   t1, t1, s10
14:csrr t0, mip
  and   t0, t0, t1
  bnez  t0, 14b
  li    s9, 1
  mret

  # The testbench rewrites the li: its own I$ line
  .balign 32
  .globl getval
getval:
  li    a0, 0
  ret
  .balign 32

msg:
  .asciz "BlackParrot\n"
causes:
  .byte 3, 7, 11, 9

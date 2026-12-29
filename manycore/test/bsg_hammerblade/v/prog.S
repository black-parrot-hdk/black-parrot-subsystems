# The program BlackParrot runs in bsg_hammerblade (testbench.sv): RV64I,
# machine mode, linked at the DRAM base 0x8000_0000, which the BlackParrot
# tile maps onto the manycore's vcaches (the testbench loads it there).
#   1. prints "BlackParrot\n" with byte stores to PUTCHAR (host, through MMIO)
#   2. reads back the DRAM pod the host wrote into the bridge; stores and loads
#      words and dwords in the bridge's scratchpad
#   3. writes LINES 64-byte lines in two D$ sets (more lines than ways, so
#      lines go back to DRAM, alternating the tile's two DRAM links, which
#      the testbench doesn't check), each dword its own address ^ MAGIC, and
#      reads them all back
#   4. MMIO to manycore tile (4,2)'s DMEM: word stores, a byte store, loads;
#      MMIO to the north vcache at x=4: a store and a load
#   5. FIFO: sends a store-word to the host (side 1 of the host switch) and
#      waits for its credit; sends a load of tile (4,2)'s DMEM and checks the
#      response; then waits for the store the host sends back and checks it
#   6. writes 0 to FINISH, or the failing check's number (CHECK counts in s11)
# After editing, regenerate prog.svh with prog.sh (needs a RISC-V toolchain).

  .equ PUTCHAR, 0x00101000
  .equ FINISH,  0x00102000
  .equ PUTINT,  0x00105000
  .equ BRIDGE,  0x00400000      # +0x8: DRAM POD, +0x1000: scratchpad
  .equ DRAM_POD, 0x11           # pod x 1, pod y 1
  .equ REGION,  0x80100000
  .equ STRIDE,  0x1000          # 64 D$ sets x 64 bytes
  .equ LINES,   20              # 10 per D$ set; the D$ has 8 ways
  .equ MAGIC,   0x5a5aa5a5
  .equ TILE,    0xc004100100    # MMIO compute: y 2 [31:25], x 4 [24:18], DMEM byte 0x100
  .equ VCACHE,  0x8080040000    # MMIO vcache: north row, x 4 [35:29], EPA 0x10000
  # FIFO registers
  .equ REQ_FIFO,       0x00501000
  .equ REQ_CREDITS,    0x00502000
  .equ RSP_FIFO,       0x00503000
  .equ RSP_ENTRIES,    0x00504000
  .equ MC_REQ_FIFO,    0x00505000
  .equ MC_REQ_ENTRIES, 0x00506000
  .equ EP_CREDITS,     0x00509000

  .macro CHECK r, v
  addi  s11, s11, 1
  li    t6, \v
  bne   \r, t6, fail
  .endm

  # Push a 128-bit packet (lo, hi registers) into REQ FIFO, a credit per half
  # (s6: REQ FIFO, s7: REQ CREDITS)
  .macro PUSH lo, hi
1:ld    t5, 0(s7)
  beqz  t5, 1b
  sd    \lo, 0(s6)
2:ld    t5, 0(s7)
  beqz  t5, 2b
  sd    \hi, 0(s6)
  .endm

  # Read register \a into \r until it is nonzero (nz) or zero (z)
  .macro POLL_NZ r, a
  li    t5, \a
1:ld    \r, 0(t5)
  beqz  \r, 1b
  .endm
  .macro POLL_Z r, a
  li    t5, \a
1:ld    \r, 0(t5)
  bnez  \r, 1b
  .endm

  # Two 64-bit reads of 128-bit FIFO entry \a: low half to \lo, high to \hi
  .macro POP lo, hi, a
  li    t5, \a
  ld    \lo, 0(t5)
  ld    \hi, 0(t5)
  .endm

  .text
  .globl _start
_start:
  li    s11, 0

# 1. putchar
  li    s0, PUTCHAR
  la    s1, msg
1:lbu   t0, 0(s1)
  beqz  t0, 2f
  sb    t0, 0(s0)
  addi  s1, s1, 1
  j     1b

# 2. bridge
2:li    s0, BRIDGE
  lw    t0, 8(s0)
  CHECK t0, DRAM_POD
  li    s0, BRIDGE + 0x1000
  li    t0, 0x11223344          # a dword by words: each store keeps the other
  sw    t0, 0(s0)
  li    t0, 0x55667788
  sw    t0, 4(s0)
  lwu   t0, 0(s0)
  CHECK t0, 0x11223344
  lwu   t0, 4(s0)
  CHECK t0, 0x55667788
  ld    t0, 0(s0)
  CHECK t0, 0x5566778811223344
  li    t0, 0x0123456789abcdef  # the next one at once
  sd    t0, 8(s0)
  lwu   t0, 12(s0)
  CHECK t0, 0x01234567
  ld    t0, 8(s0)
  CHECK t0, 0x0123456789abcdef

# 3. DRAM
  li    s2, REGION
  li    s3, LINES
  li    s4, STRIDE
  li    s5, MAGIC
  mv    t0, s2
  li    t1, 0
3:slli  t2, t1, 7               # odd lines 0x80 over: the other set, the other link
  andi  t2, t2, 0x80
  add   t2, t2, t0
  li    t3, 8
4:xor   t4, t2, s5
  sd    t4, 0(t2)
  addi  t2, t2, 8
  addi  t3, t3, -1
  bnez  t3, 4b
  add   t0, t0, s4
  addi  t1, t1, 1
  bne   t1, s3, 3b

  addi  s11, s11, 1
  mv    t0, s2
  li    t1, 0
5:slli  t2, t1, 7
  andi  t2, t2, 0x80
  add   t2, t2, t0
  li    t3, 8
6:ld    t4, 0(t2)
  xor   t5, t2, s5
  bne   t4, t5, fail
  addi  t2, t2, 8
  addi  t3, t3, -1
  bnez  t3, 6b
  add   t0, t0, s4
  addi  t1, t1, 1
  bne   t1, s3, 5b

# 4. MMIO
  li    s0, TILE
  li    t0, 0x600dcafe
  sw    t0, 0(s0)
  li    t0, 0x12345678
  sw    t0, 4(s0)
  li    t0, 0x99
  sb    t0, 1(s0)
  lwu   t0, 0(s0)
  CHECK t0, 0x600d99fe
  lw    t0, 4(s0)
  CHECK t0, 0x12345678
  li    s0, VCACHE
  li    t0, 0xfeedf00d
  sw    t0, 0(s0)
  lwu   t0, 0(s0)
  CHECK t0, 0xfeedf00d

# 5. FIFO (byte-aligned packets: lo = {payload, src_y, src_x, y, x},
#    hi = {addr, op, reg_id}; responses lo = {type, data, reg_id, y, x})
  li    s6, REQ_FIFO
  li    s7, REQ_CREDITS
  # store-word 0xb0a710ad to the host (4,0), EPA 0x400_0010, from (5,6)
  li    t0, 0xb0a710ad06050004
  li    t1, 0x0400001002 << 8 | 7
  PUSH  t0, t1
  POLL_Z t0, EP_CREDITS
  # load-word of tile (4,2)'s DMEM word 0x40 (the word stored above)
  li    t0, 0x0000000006050204
  li    t1, 0x0000004000 << 8 | 9
  PUSH  t0, t1
  POLL_NZ t0, RSP_ENTRIES
  POP   t0, t1, RSP_FIFO
  CHECK t0, 0x01600d99fe090605
  CHECK t1, 0
  POLL_Z t0, EP_CREDITS
  # the store the host sends back: a full-mask store from (4,0)
  POLL_NZ t0, MC_REQ_ENTRIES
  POP   t0, t1, MC_REQ_FIFO
  CHECK t0, 0xc0de123400040605
  srli  t1, t1, 16
  CHECK t1, 0x123

# 6. finish
  li    t0, FINISH
  sw    zero, 0(t0)
11:j    11b

fail:
  li    t0, FINISH
  sw    s11, 0(t0)
12:j    12b

msg:
  .asciz "BlackParrot\n"

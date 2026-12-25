// metatile.asm
// Optimized metatile window renderer (KickAssembler / C64).
//
// Modes:
//   1 = raw 1x1 (map byte is the screen char)
//   2 = 2x2 metatile (map byte is a tile id)
//   3 = 3x3 metatile (map byte is a tile id)
//
// Metatile data layout (mode 2 / 3): parallel slot arrays, each one full
// page (256 bytes), page-aligned, contiguous, indexed by tileId.
//   mode 2: 4 pages = TL, TR, BL, BR     (slot index = OffY*2 + OffX)
//   mode 3: 9 pages = row-major 3x3      (slot index = OffY*3 + OffX)
// MT_MetaPtrHi is the hi-byte of the first page; lo byte is always 0.
//
// Colour bank layout (MT_COLOR_MAP_PERCELL on modes 2/3): same scheme —
// parallel slot pages of 256 bytes each, page-aligned, indexed by tileId.
// MT_ColorSrcHi is the hi-byte of the first page; lo byte is ignored.
// Per cell colour = MT_ColorSrcHi'th page + slot, byte tileId.
//
// Optimizations:
//   * Modes 2/3 fetch each map cell once and emit its 2-3 characters inline,
//     instead of re-reading the map and re-testing OffX for every character.
//   * All loads/stores in the cell loops are absolute-indexed, with operands
//     patched per row; Y = tile id, X = output column.
//   * Colour handling is patched into the loops once per render, so a cell
//     never tests the colour mode.
//   * The in-bounds column count is the same on every row, so it is computed
//     once per render. The map row offset uses a multiply, not a Y-long loop.
//
// Zero page used during MT_RenderWindow (transient, not preserved):
//   $02/$03  MT_ZP_MAP   (map row ptr; mode 1 has MT_X already added)
//   $04/$05  MT_ZP_TGT   (screen target row ptr)
//   $06/$07  MT_ZP_CTGT  (colour target row ptr)
//   $08      MT_ZP_COLS  (columns per row that hit real map cells)
//   $09      MT_ZP_MX    (map column of the next cell, modes 2/3)

.const MT_ZP_MAP  = $02
.const MT_ZP_TGT  = $04
.const MT_ZP_CTGT = $06
.const MT_ZP_COLS = $08
.const MT_ZP_MX   = $09

// Colour mode values for MT_ColorMode.
.const MT_COLOR_NONE         = 0 // skip colour RAM writes entirely
.const MT_COLOR_FILL         = 1 // every cell + fill tail gets MT_ColorFill
.const MT_COLOR_MAP          = 2 // mode 1: parallel colour map at MT_ColorSrcPtr
                                 // modes 2/3: 256-byte colour-per-tileId table
.const MT_COLOR_MAP_PERCELL  = 3 // mode 1: same as MAP (parallel per-cell map)
                                 // modes 2/3: parallel slot pages, 1 colour per
                                 //            child cell of each metatile id
                                 //            (MT_ColorSrcHi page-aligned; lo ignored)

// ------------------------------------------------------------
// Public config block (set by caller before MT_RenderWindow). The 'D' command
// fills this block directly, so its order MUST match the wire argument order.
// ------------------------------------------------------------
MT_TileMode:      .byte 1
MT_MapPtrLo:      .byte 0
MT_MapPtrHi:      .byte 0
MT_MapWidth:      .byte 25
MT_MapHeight:     .byte 25
MT_MetaPtrHi:     .byte 0       // page-aligned slot pages base hi byte
MT_TargetPtrLo:   .byte <$0400
MT_TargetPtrHi:   .byte >$0400
MT_TargetStride:  .byte 40
MT_WindowWidth:   .byte 5
MT_WindowHeight:  .byte 5
MT_X:             .byte 0
MT_Y:             .byte 0
MT_OffX:          .byte 0
MT_OffY:          .byte 0
MT_FillChar:      .byte 32
// Colour config (added):
MT_ColorMode:     .byte 0       // 0=NONE, 1=FILL, 2=MAP
MT_ColorTgtLo:    .byte <$d800
MT_ColorTgtHi:    .byte >$d800
MT_ColorSrcLo:    .byte 0       // mode 1: per-cell colour map base
MT_ColorSrcHi:    .byte 0       // modes 2/3: per-tileId 256B table base
MT_ColorFill:     .byte 14      // FILL colour, also used for edge tail in MAP

// ------------------------------------------------------------
// Internal state.
// ------------------------------------------------------------
MT_CRowLo:        .byte 0       // colour-map row ptr (mode 1 + colour map only)
MT_CRowHi:        .byte 0
MT_RowMapY:       .byte 0       // map row being drawn
MT_RowOffY:       .byte 0       // character row within that map row
MT_SlotOff:       .byte 0       // RowOffY * TileMode = first slot page of the row
MT_RowsLeft:      .byte 0
MT_Tmp:           .byte 0

// ------------------------------------------------------------
// MT_RenderWindow -- public entry point.
// ------------------------------------------------------------
MT_RenderWindow:
  jsr mt_normalize
  lda MT_WindowHeight
  sta MT_RowsLeft
  beq mt_render_exit
  lda MT_WindowWidth
  bne mt_render_setup
mt_render_exit:
  rts
mt_render_setup:
  jsr mt_compute_cols
  jsr mt_setup_rows
  jsr mt_setup_colour

mt_row_loop:
  // Point every store at this row.
  lda MT_ZP_TGT
  sta mt_m1_tgt+1
  sta mt_s0_tgt+1
  sta mt_s1_tgt+1
  sta mt_s2_tgt+1
  lda MT_ZP_TGT+1
  sta mt_m1_tgt+2
  sta mt_s0_tgt+2
  sta mt_s1_tgt+2
  sta mt_s2_tgt+2
  lda MT_ZP_CTGT
  sta mt_m1_ctgt+1
  sta mt_s0_ctgt+1
  sta mt_s1_ctgt+1
  sta mt_s2_ctgt+1
  lda MT_ZP_CTGT+1
  sta mt_m1_ctgt+2
  sta mt_s0_ctgt+2
  sta mt_s1_ctgt+2
  sta mt_s2_ctgt+2

  ldx #0                        // X = output column from here on
  lda MT_RowMapY
  cmp MT_MapHeight
  bcs mt_row_tail               // below the map: the whole row is fill
  lda MT_ZP_COLS
  beq mt_row_tail
  lda MT_TileMode
  cmp #1
  bne mt_row_tiles
  jmp mt_row_mode1

mt_row_tiles:
  // Slot pages for this row: MetaPtrHi + OffY*mode + {0,1,2}
  lda MT_MetaPtrHi
  clc
  adc MT_SlotOff
  sta mt_s0_load+2
  clc
  adc #1
  sta mt_s1_load+2
  clc
  adc #1
  sta mt_s2_load+2
  lda MT_ColorMode
  cmp #MT_COLOR_MAP_PERCELL
  bne mt_row_first_cell
  lda MT_TileMode
  cmp #2
  bne mt_row_first_cell         // mode 3 treats PERCELL as MAP
  lda MT_ColorSrcHi
  clc
  adc MT_SlotOff
  sta mt_s0_cload+2
  clc
  adc #1
  sta mt_s1_cload+2
mt_row_first_cell:
  lda MT_X
  sta MT_ZP_MX
  clv                           // the NONE colour patch is a `bvc`
  ldy MT_ZP_MX
  inc MT_ZP_MX
  lda (MT_ZP_MAP),y
  tay
mt_row_enter:
  jmp mt_s0_load                // SMC: slot selected by MT_OffX

// Fill the rest of the row. X = columns already drawn.
mt_row_tail:
  clv
  txa
  tay
mt_tail_loop:
  cpy MT_WindowWidth
  bcs mt_row_end
  lda MT_FillChar
  sta (MT_ZP_TGT),y
mt_tail_cload:
  lda MT_ColorFill              // SMC: NONE = bvc past the colour store
  sta (MT_ZP_CTGT),y
  iny
  bne mt_tail_loop              // always (window width <= 255)

mt_row_end:
  dec MT_RowsLeft
  beq mt_render_done
  jsr mt_next_row
  jmp mt_row_loop
mt_render_done:
  rts

// ------------------------------------------------------------
// Mode 1: the map byte is the screen code.
// ------------------------------------------------------------
mt_row_mode1:
  lda MT_ZP_MAP
  sta mt_m1_load+1
  lda MT_ZP_MAP+1
  sta mt_m1_load+2
  lda mt_m1_cload
  cmp #$bd                      // colour map in use? then track its row
  bne mt_m1_go
  lda MT_CRowLo
  sta mt_m1_cload+1
  lda MT_CRowHi
  sta mt_m1_cload+2
mt_m1_go:
  clv
mt_m1_load:
  lda $ffff,x
mt_m1_tgt:
  sta $ffff,x
mt_m1_cload:
  lda $ffff,x                   // SMC, see mt_setup_colour
mt_m1_ctgt:
  sta $ffff,x
  inx
  cpx MT_ZP_COLS
  bne mt_m1_load
  jmp mt_row_tail

// ------------------------------------------------------------
// Modes 2/3: one pass per map cell. Y = tile id, X = output column.
// ------------------------------------------------------------
mt_cell:
  ldy MT_ZP_MX
  inc MT_ZP_MX
  lda (MT_ZP_MAP),y
  tay
mt_s0_load:
  lda $ff00,y                   // SMC: slot page (hi per row)
mt_s0_tgt:
  sta $ffff,x
mt_s0_cload:
  lda $ffff,y                   // SMC, see mt_setup_colour
mt_s0_ctgt:
  sta $ffff,x
  inx
  cpx MT_ZP_COLS
  beq mt_row_tail
mt_s1_load:
  lda $ff00,y
mt_s1_tgt:
  sta $ffff,x
mt_s1_cload:
  lda $ffff,y
mt_s1_ctgt:
  sta $ffff,x
  inx
  cpx MT_ZP_COLS
  beq mt_row_tail_jump
mt_s1_next:
  jmp mt_cell                   // SMC: mode 2 = mt_cell, mode 3 = mt_s2_load
mt_s2_load:
  lda $ff00,y
mt_s2_tgt:
  sta $ffff,x
mt_s2_cload:
  lda $ffff,y
mt_s2_ctgt:
  sta $ffff,x
  inx
  cpx MT_ZP_COLS
  bne mt_cell
mt_row_tail_jump:
  jmp mt_row_tail

// ------------------------------------------------------------
// mt_normalize -- clamp mode and offsets to valid ranges.
// ------------------------------------------------------------
mt_normalize:
  lda MT_TileMode
  beq mt_norm_mode1
  cmp #4
  bcc mt_norm_offx
mt_norm_mode1:
  lda #1
  sta MT_TileMode
mt_norm_offx:
  lda MT_OffX
  cmp MT_TileMode
  bcc mt_norm_offy
  lda #0
  sta MT_OffX
mt_norm_offy:
  lda MT_OffY
  cmp MT_TileMode
  bcc mt_norm_done
  lda #0
  sta MT_OffY
mt_norm_done:
  rts

// ------------------------------------------------------------
// mt_compute_cols -- MT_ZP_COLS = min(WindowWidth, (MapWidth-X)*mode - OffX),
// or 0 if X is past the right edge of the map. Every cell covers at least one
// column, so with WindowWidth or more cells left the row is full; testing that
// first also keeps the multiply from overflowing on wide maps.
// ------------------------------------------------------------
mt_compute_cols:
  lda MT_MapWidth
  sec
  sbc MT_X
  beq mt_cols_none
  bcc mt_cols_none
  cmp MT_WindowWidth
  bcs mt_cols_full
  sta MT_Tmp
  ldx MT_TileMode
mt_cols_mul:
  dex
  beq mt_cols_have
  clc
  adc MT_Tmp
  bcs mt_cols_full
  bcc mt_cols_mul
mt_cols_have:
  sec
  sbc MT_OffX
  cmp MT_WindowWidth
  bcc mt_cols_set
mt_cols_full:
  lda MT_WindowWidth
  bne mt_cols_set               // always (zero width returned earlier)
mt_cols_none:
  lda #0
mt_cols_set:
  sta MT_ZP_COLS
  rts

// ------------------------------------------------------------
// mt_setup_rows -- pointers and counters for the first row, plus the jumps
// that depend on tile mode and OffX.
// ------------------------------------------------------------
mt_setup_rows:
  lda MT_TargetPtrLo
  sta MT_ZP_TGT
  lda MT_TargetPtrHi
  sta MT_ZP_TGT+1
  lda MT_ColorTgtLo
  sta MT_ZP_CTGT
  lda MT_ColorTgtHi
  sta MT_ZP_CTGT+1

  // A:MT_ZP_MX = MT_Y * MT_MapWidth
  lda MT_Y
  sta MT_RowMapY
  sta MT_ZP_MX
  lda #0
  ldx #8
  lsr MT_ZP_MX
mt_mul_loop:
  bcc mt_mul_skip
  clc
  adc MT_MapWidth
mt_mul_skip:
  ror
  ror MT_ZP_MX
  dex
  bne mt_mul_loop
  // Mode 1 indexes its maps by output column, so fold MT_X in here.
  sta MT_Tmp
  lda MT_TileMode
  cmp #1
  bne mt_offset_done
  lda MT_ZP_MX
  clc
  adc MT_X
  sta MT_ZP_MX
  bcc mt_offset_done
  inc MT_Tmp
mt_offset_done:
  lda MT_ZP_MX
  clc
  adc MT_MapPtrLo
  sta MT_ZP_MAP
  lda MT_Tmp
  adc MT_MapPtrHi
  sta MT_ZP_MAP+1
  lda MT_ZP_MX
  clc
  adc MT_ColorSrcLo
  sta MT_CRowLo
  lda MT_Tmp
  adc MT_ColorSrcHi
  sta MT_CRowHi

  // SlotOff = OffY * TileMode
  lda #0
  ldx MT_OffY
  stx MT_RowOffY
  beq mt_slotoff_done
mt_slotoff_loop:
  clc
  adc MT_TileMode
  dex
  bne mt_slotoff_loop
mt_slotoff_done:
  sta MT_SlotOff

  // Each row enters its first cell at slot OffX.
  ldx MT_OffX
  lda mt_enter_lo,x
  sta mt_row_enter+1
  lda mt_enter_hi,x
  sta mt_row_enter+2
  // After slot 1, mode 2 fetches the next cell and mode 3 goes on to slot 2.
  lda #<mt_cell
  ldx #>mt_cell
  ldy MT_TileMode
  cpy #3
  bne mt_s1_next_set
  lda #<mt_s2_load
  ldx #>mt_s2_load
mt_s1_next_set:
  sta mt_s1_next+1
  stx mt_s1_next+2
  rts
mt_enter_lo: .byte <mt_s0_load, <mt_s1_load, <mt_s2_load
mt_enter_hi: .byte >mt_s0_load, >mt_s1_load, >mt_s2_load

// ------------------------------------------------------------
// mt_setup_colour -- patch the colour half of every cell loop. Each site is
// `lda src` (3 bytes) + `sta colour,x` (3 bytes); the tail site's store is 2.
//   NONE     bvc over the store (V is clear in the loops): costs 3 cycles
//   FILL     lda MT_ColorFill
//   MAP      lda ColorSrc,y  (Y = tile id);  mode 1: lda ColorRow,x
//   PERCELL  like MAP but a page-aligned slot page, hi byte patched per row
//            (mode 2 only)
// Unknown colour modes behave as FILL.
// ------------------------------------------------------------
mt_setup_colour:
  lda #$ad                      // tail: lda MT_ColorFill
  ldx #<MT_ColorFill
  ldy MT_ColorMode
  bne mt_tail_patch
  lda #$50                      // tail: bvc +3
  ldx #3
mt_tail_patch:
  sta mt_tail_cload
  stx mt_tail_cload+1
  tya
  beq mt_colour_none
  cmp #MT_COLOR_MAP
  beq mt_colour_map
  cmp #MT_COLOR_MAP_PERCELL
  beq mt_colour_percell
  lda #$ad                      // FILL: lda MT_ColorFill
  ldx #<MT_ColorFill
  ldy #>MT_ColorFill
  bne mt_colour_all
mt_colour_none:
  lda #$50                      // NONE: bvc +4 (Y is a dead byte)
  ldx #4
mt_colour_all:
  sta mt_m1_cload
  stx mt_m1_cload+1
  sty mt_m1_cload+2
  bne mt_colour_slots
mt_colour_percell:
  ldx #0                        // mode 2: page-aligned
  ldy MT_TileMode
  cpy #2
  beq mt_colour_tiles
mt_colour_map:
  ldx MT_ColorSrcLo
mt_colour_tiles:
  lda #$bd                      // mode 1: lda ColorRow,x (operand set per row)
  sta mt_m1_cload
  lda #$b9                      // modes 2/3: lda ColorSrc,y
  ldy MT_ColorSrcHi
mt_colour_slots:
  sta mt_s0_cload
  sta mt_s1_cload
  sta mt_s2_cload
  stx mt_s0_cload+1
  stx mt_s1_cload+1
  stx mt_s2_cload+1
  sty mt_s0_cload+2
  sty mt_s1_cload+2
  sty mt_s2_cload+2
  rts

// ------------------------------------------------------------
// mt_next_row -- step both targets down by the stride; after the last
// character row of a tile, move the map pointers down one map row.
// ------------------------------------------------------------
mt_next_row:
  lda MT_ZP_TGT
  clc
  adc MT_TargetStride
  sta MT_ZP_TGT
  bcc mt_next_ctgt
  inc MT_ZP_TGT+1
mt_next_ctgt:
  lda MT_ZP_CTGT
  clc
  adc MT_TargetStride
  sta MT_ZP_CTGT
  bcc mt_next_slot
  inc MT_ZP_CTGT+1
mt_next_slot:
  lda MT_SlotOff
  clc
  adc MT_TileMode
  sta MT_SlotOff
  inc MT_RowOffY
  lda MT_RowOffY
  cmp MT_TileMode
  bcc mt_next_done
  lda #0
  sta MT_RowOffY
  sta MT_SlotOff
  inc MT_RowMapY
  lda MT_ZP_MAP
  clc
  adc MT_MapWidth
  sta MT_ZP_MAP
  bcc mt_next_crow
  inc MT_ZP_MAP+1
mt_next_crow:
  lda MT_CRowLo
  clc
  adc MT_MapWidth
  sta MT_CRowLo
  bcc mt_next_done
  inc MT_CRowHi
mt_next_done:
  rts

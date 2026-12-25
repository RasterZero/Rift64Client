// Screen display routines.
//
// Character output, cursor management, screen clearing, and the
// screen/color RAM lookup tables used by all display operations.

print_string:
  stx ptr
  sty ptr+1
  ldy #0
print_loop:
  lda (ptr),y
  beq print_done
  sty string_index
  jsr print_char
  ldy string_index
  iny
  bne print_loop
print_done:
  rts

clear_screen:
  // Preserve current background and border colors to avoid visible flashing
  // when the host clears and then immediately applies a new palette.
  lda #1
  sta text_color
  lda #0
  sta cursor_x
  sta cursor_y
  sta cursor_visible
  // Clear 4 x 250 cells per pass, counting X down from 250, so every store is
  // based one byte below its block. Colour RAM is fixed at $D800 by hardware.
  ldx screen_base_hi
  stx clear_scr_p1+2
  inx
  stx clear_scr_p2+2
  inx
  stx clear_scr_p3+2
  ldx screen_base_hi
  dex
  stx clear_scr_p0+2
  ldx #250
clear_page:
  lda #32
clear_scr_p0:
  sta $03ff,x
clear_scr_p1:
  sta $04f9,x
clear_scr_p2:
  sta $05f3,x
clear_scr_p3:
  sta $06ed,x
  lda #1
  sta $d800-1,x
  sta $d800+249,x
  sta $d800+499,x
  sta $d800+749,x
  dex
  bne clear_page
  rts

// Zero-page pointers to the current screen/colour row, set by set_row. They
// share $f7-$fa with the 'O' copy command; both are transient within a single
// command, and no IRQ/NMI code touches them.
.const SCR_ROW = $f7
.const COL_ROW = $f9

// Point SCR_ROW/COL_ROW at text row X (0..24). Preserves X, Y and carry.
set_row:
  lda screen_lo,x
  sta SCR_ROW
  sta COL_ROW
  lda screen_hi,x
  sta SCR_ROW+1
  lda color_hi,x
  sta COL_ROW+1
  rts

// Start a run of text: Y = cursor_x and the row pointers follow cursor_y.
// Returns carry SET (pointers untouched) if the cursor row is off-screen.
text_begin:
  ldy cursor_x
  ldx cursor_y
  cpx #25
  bcc set_row
  rts

// Print one character at column Y of the current row and advance Y. CR/LF and
// running past column 39 move to the next row (cursor_x/cursor_y and the row
// pointers are updated). The caller stores Y to cursor_x when its run ends.
text_put:
  cmp #$41
  bcc text_put_low
  cmp #$5b
  bcs text_put_high
  sbc #$3f                  // carry is clear, so this subtracts $40: A-Z -> 1-26
  bne text_put_store
text_put_high:
  cmp #$7f
  bcc text_put_store
text_put_dot:
  lda #46
  bne text_put_store
text_put_low:
  cmp #$20
  bcs text_put_store
  cmp #$0d
  beq text_newline
  cmp #$0a
  bne text_put_dot
text_newline:
  ldy #0
  sty cursor_x
  ldx cursor_y
  inx
  cpx #25
  bcc text_newline_row
  ldx #24
text_newline_row:
  stx cursor_y
  jmp set_row
text_put_store:
  sta (SCR_ROW),y
  lda text_color
  sta (COL_ROW),y
  iny
  cpy #40
  bcs text_newline
  rts

// Print one character at the cursor (single-character entry to text_put).
print_char:
  cmp #$0a
  beq text_newline
  cmp #$0d
  beq text_newline
  pha
  jsr text_begin
  pla
  bcs print_done_char       // row off-screen: drop char, never index past the 25-row tables
  jsr text_put
  sty cursor_x
print_done_char:
  rts

show_cursor:
  lda cursor_enabled
  beq show_cursor_done
  lda cursor_visible
  bne show_cursor_done
  ldx cursor_x
  cpx #40
  bcs show_cursor_done
  jsr text_begin
  bcs show_cursor_done
  lda (SCR_ROW),y
  sta cursor_saved_char
  lda (COL_ROW),y
  sta cursor_saved_color
  lda #160
  sta (SCR_ROW),y
  lda text_color
  sta (COL_ROW),y
  lda #1
  sta cursor_visible
show_cursor_done:
  rts

hide_cursor:
  lda cursor_visible
  beq hide_cursor_done
  jsr text_begin
  bcs hide_cursor_off
  lda cursor_saved_char
  sta (SCR_ROW),y
  lda cursor_saved_color
  sta (COL_ROW),y
hide_cursor_off:
  lda #0
  sta cursor_visible
hide_cursor_done:
  rts

// Start one row of a window: window_col = width left, Y = first column, row
// pointers follow cursor_y. For an off-screen row Y starts at 40, so cell_put
// discards the whole row (a window is at most 40 wide, so Y cannot wrap).
window_row_begin:
  lda window_width
  sta window_col
  ldy window_start_x
  ldx cursor_y
  cpx #25
  bcc window_row_visible
  ldy #40
  rts
window_row_visible:
  jmp set_row

// Store screen code A at column Y (dropped if Y >= 40), then advance Y.
// Preserves X.
cell_put:
  cpy #40
  bcs cell_put_skip
  sta (SCR_ROW),y
  lda text_color
  sta (COL_ROW),y
cell_put_skip:
  iny
  rts

// Screen and color RAM row address lookup tables.
screen_lo:
  .byte $00,$28,$50,$78,$a0,$c8,$f0,$18
  .byte $40,$68,$90,$b8,$e0,$08,$30,$58
  .byte $80,$a8,$d0,$f8,$20,$48,$70,$98,$c0
screen_hi:
  .byte $04,$04,$04,$04,$04,$04,$04,$05
  .byte $05,$05,$05,$05,$05,$06,$06,$06
  .byte $06,$06,$06,$06,$07,$07,$07,$07,$07
// color_lo values are identical to screen_lo — reuse the same table.
.label color_lo = screen_lo
color_hi:
  .byte $d8,$d8,$d8,$d8,$d8,$d8,$d8,$d9
  .byte $d9,$d9,$d9,$d9,$d9,$da,$da,$da
  .byte $da,$da,$da,$da,$db,$db,$db,$db,$db

// apply_screen_base — derive the screen-matrix base from the active VIC bank
// (video_bank_bits) and screen slot ($D018 high nibble in video_d018_value),
// store it in screen_base_hi, and rebuild the screen_hi row table. Called by the
// 'F'/'I' command handlers after they program $DD00/$D018, so the CPU draw base
// always tracks the VIC's view. Colour RAM is fixed at $D800 and is not rebased.
//
//   screen_base_hi = (~video_bank_bits & 3) * $40   (VIC bank base, hi byte)
//                  + ((video_d018_value >> 4) & $0F) * $04   (screen slot pages)
apply_screen_base:
  lda video_d018_value
  lsr
  lsr
  lsr
  lsr                          // A = screen slot 0..15
  asl
  asl                          // * 4 pages per 1KB slot
  sta screen_base_hi           // hold slot contribution
  lda video_bank_bits
  eor #$ff
  and #$03                     // VIC bank index 0..3
  tax
  lda screen_bank_base_hi,x
  clc
  adc screen_base_hi
  sta screen_base_hi
  // Rebuild screen_hi[i] = screen_base_hi + screen_page_delta[i].
  ldx #24
apply_screen_base_loop:
  lda screen_page_delta,x
  clc
  adc screen_base_hi
  sta screen_hi,x
  dex
  bpl apply_screen_base_loop
  rts

// VIC bank base hi byte indexed by bank number (0=$0000..3=$C000).
screen_bank_base_hi:
  .byte $00,$40,$80,$c0
// Per-row page offset of the screen base ($00/$01/$02/$03), one per text row.
screen_page_delta:
  .byte $00,$00,$00,$00,$00,$00,$00,$01
  .byte $01,$01,$01,$01,$01,$02,$02,$02
  .byte $02,$02,$02,$02,$03,$03,$03,$03,$03

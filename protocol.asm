// Protocol command handlers.
//
// Dispatches incoming RIFT64 protocol bytes to the appropriate handler.
// Includes all command implementations: text, color, position, window,
// border, scroll, memory, sprite, frame, capabilities, and helpers.

poll_keyboard:
  jsr GETIN
  beq poll_keyboard_done
  jsr sw_putxfer
poll_keyboard_done:
  rts

// Dispatcher: '?', '@' and 'A'-'Z' are contiguous ($3f-$5a), so those commands
// index the handler tables directly; '!', '#' and '~' take the slots after them.
// Control then transfers through an RTS trampoline (push handler-1, rts). This
// is stack-safe: protocol_handle_byte is jsr'd from protocol_loop and every
// handler eventually rts's back to it.
.const PHB_FIRST = $3f      // '?'
.const PHB_DIRECT = 28      // '?', '@', 'A'-'Z'
protocol_handle_byte:
  and #$7f
  sec
  sbc #PHB_FIRST
  tax
  cpx #PHB_DIRECT
  bcc phb_found
  ldx #PHB_DIRECT
  cmp #$e2                  // '!' - '?'
  beq phb_found
  inx
  cmp #$e4                  // '#' - '?'
  beq phb_found
  inx
  cmp #$3f                  // '~' - '?'
  beq phb_found
  rts                       // no matching command -> ignore
phb_found:
  lda phb_hi,x
  pha
  lda phb_lo,x
  pha
  rts                       // jumps to (handler-1)+1 = handler

// Handler addresses minus 1 (RTS trampoline): ? @ A-Z, then ! # ~
phb_lo:
  .byte <(protocol_capabilities-1), <(protocol_sprite_position-1), <(protocol_audio-1)
  .byte <(protocol_border-1), <(protocol_clear-1), <(protocol_draw_metatile-1)
  .byte <(protocol_erase_line-1), <(protocol_charset_bank-1), <(protocol_scroll_region-1)
  .byte <(protocol_cursor_visibility-1), <(protocol_display_mode-1), <(protocol_telemetry-1)
  .byte <(protocol_color-1), <(protocol_length_text-1), <(protocol_memory_store-1)
  .byte <(protocol_raster_split-1), <(protocol_copy_memory-1), <(protocol_position-1)
  .byte <(protocol_color_block-1), <(protocol_restore_buffer-1), <(protocol_save_buffer-1)
  .byte <(protocol_colored_text-1), <(protocol_sprite_mc-1), <(protocol_colored_window-1)
  .byte <(protocol_window-1), <(protocol_checked_window-1), <(protocol_sprite_set-1)
  .byte <(protocol_checked_memory-1), <(protocol_text-1), <(protocol_animator-1)
  .byte <(protocol_frame-1)
phb_hi:
  .byte >(protocol_capabilities-1), >(protocol_sprite_position-1), >(protocol_audio-1)
  .byte >(protocol_border-1), >(protocol_clear-1), >(protocol_draw_metatile-1)
  .byte >(protocol_erase_line-1), >(protocol_charset_bank-1), >(protocol_scroll_region-1)
  .byte >(protocol_cursor_visibility-1), >(protocol_display_mode-1), >(protocol_telemetry-1)
  .byte >(protocol_color-1), >(protocol_length_text-1), >(protocol_memory_store-1)
  .byte >(protocol_raster_split-1), >(protocol_copy_memory-1), >(protocol_position-1)
  .byte >(protocol_color_block-1), >(protocol_restore_buffer-1), >(protocol_save_buffer-1)
  .byte >(protocol_colored_text-1), >(protocol_sprite_mc-1), >(protocol_colored_window-1)
  .byte >(protocol_window-1), >(protocol_checked_window-1), >(protocol_sprite_set-1)
  .byte >(protocol_checked_memory-1), >(protocol_text-1), >(protocol_animator-1)
  .byte >(protocol_frame-1)

protocol_text:
  jsr text_begin
  bcs protocol_text_drop
protocol_text_loop:
  jsr protocol_read_byte
  and #$7f
  cmp #$20
  bcs protocol_text_put
  cmp #13
  beq protocol_text_done
  cmp #10
  beq protocol_text_done
protocol_text_put:
  jsr text_put
  jmp protocol_text_loop
protocol_text_done:
  sty cursor_x
  rts
// Cursor row is off-screen: nothing can be drawn, so just skip to the CR/LF.
protocol_text_drop:
  jsr protocol_read_byte
  and #$7f
  cmp #13
  beq protocol_done
  cmp #10
  bne protocol_text_drop
  rts

protocol_colored_text:
  jsr protocol_read_hex_nibble
  and #$0f
  sta text_color
  jmp protocol_text

protocol_color:
  jsr protocol_read_hex_nibble
  and #$0f
  sta $d021
  sta $d020
  jsr protocol_read_hex_nibble
  and #$0f
  sta text_color
protocol_done:
  rts

protocol_charset_bank:
  jsr protocol_read_hex_nibble
  and #$07
  sta video_bank_bits
  lda $dd02
  ora #%00000011
  sta $dd02
  lda $dd00
  and #%11111100
  ora video_bank_bits
  sta $dd00
  jsr protocol_read_hex_byte
  sta video_d018_value
  lda video_d018_value
  sta $d018
  jsr apply_screen_base
  jmp protocol_ack

protocol_display_mode:
  jsr protocol_read_hex_byte
  sta video_mode_value
  jsr protocol_read_hex_byte
  and #$03
  sta video_bank_bits
  lda $dd02
  ora #%00000011
  sta $dd02
  lda $dd00
  and #%11111100
  ora video_bank_bits
  sta $dd00
  jsr protocol_read_hex_byte
  sta video_d018_value
  sta $d018
  jsr protocol_read_hex_byte
  sta $d011
  jsr protocol_read_hex_byte
  sta $d016
  jsr protocol_read_hex_byte
  sta $d020
  jsr protocol_read_hex_byte
  sta $d021
  jsr apply_screen_base
  jmp protocol_ack

protocol_position:
  jsr protocol_read_hex_byte
  cmp #40
  bcc protocol_position_x_ok
  lda #39
protocol_position_x_ok:
  sta cursor_x
  jsr protocol_read_hex_byte
  cmp #25
  bcc protocol_position_y_ok
  lda #24
protocol_position_y_ok:
  sta cursor_y
  rts

protocol_clear:
  jmp clear_screen

protocol_erase_line:
  jsr protocol_read_hex_byte
  beq protocol_erase_done
  sta window_col
  jsr text_begin
  bcs protocol_erase_done
protocol_erase_loop:
  lda #32
  jsr cell_put
  dec window_col
  bne protocol_erase_loop
protocol_erase_done:
  rts

protocol_capabilities:
  ldx #<capability_msg
  ldy #>capability_msg
  jmp send_string

protocol_ack:
  lda #65
  jmp sw_putxfer

protocol_nak:
  lda #78
  jmp sw_putxfer

protocol_length_text:
  jsr protocol_read_hex_byte
  sta transfer_remaining        // 0 counts down through 256 bytes
  jsr text_begin
  bcs protocol_length_text_slow
protocol_length_text_loop:
  jsr protocol_read_byte
  and #$7f
  jsr text_put
  dec transfer_remaining
  bne protocol_length_text_loop
  sty cursor_x
  jmp protocol_ack
// Cursor row is off-screen: print_char drops text until a CR/LF brings it back.
protocol_length_text_slow:
  jsr protocol_read_byte
  and #$7f
  jsr print_char
  dec transfer_remaining
  bne protocol_length_text_slow
  jmp protocol_ack

// Read transfer_remaining bytes (0 = 256) into MemoryStoreBuffer, adding each
// one to checksum_calc.
read_payload:
  ldy #0
read_payload_loop:
  jsr protocol_read_byte        // returns carry clear
  sta MemoryStoreBuffer,y
  adc checksum_calc
  sta checksum_calc
  iny
  dec transfer_remaining
  bne read_payload_loop
  rts

protocol_color_block:
  jsr protocol_read_hex_byte
  cmp #40
  bcc color_block_x_ok
  lda #39
color_block_x_ok:
  sta block_x
  jsr protocol_read_hex_byte
  cmp #25
  bcc color_block_y_ok
  lda #24
color_block_y_ok:
  sta block_y
  jsr protocol_read_hex_byte
  beq color_block_width_zero
  jmp color_block_width_have
color_block_width_zero:
  lda #1
color_block_width_have:
  sta block_width
  jsr protocol_read_hex_byte
  beq color_block_height_zero
  jmp color_block_height_have
color_block_height_zero:
  lda #1
color_block_height_have:
  sta block_height
  lda #0
  sta block_row
color_block_row_loop:
  lda block_row
  cmp block_height
  beq color_block_done
  lda block_y
  clc
  adc block_row
  cmp #25
  bcs color_block_skip_row
  tax
  lda color_lo,x
  sta color_block_store+1
  lda color_hi,x
  sta color_block_store+2
  lda #0
  sta block_col
color_block_col_loop:
  lda block_col
  cmp block_width
  beq color_block_next_row
  jsr protocol_read_byte
  and #$0f
  sta block_color
  lda block_x
  clc
  adc block_col
  cmp #40
  bcs color_block_col_done
  tay
  lda block_color
color_block_store:
  sta $d800,y
color_block_col_done:
  inc block_col
  jmp color_block_col_loop
color_block_skip_row:
  lda #0
  sta block_col
color_block_skip_loop:
  lda block_col
  cmp block_width
  beq color_block_next_row
  jsr protocol_read_byte
  inc block_col
  jmp color_block_skip_loop
color_block_next_row:
  inc block_row
  jmp color_block_row_loop
color_block_done:
  jmp protocol_ack

protocol_checked_window:
  jsr read_clamp_width
  sta window_width
  jsr read_clamp_height
  sta window_height
  jsr compute_window_total
  sta transfer_remaining
  lda #0
  sta checksum_calc
  jsr read_payload
  jsr protocol_read_hex_byte
  cmp checksum_calc
  beq checked_window_valid
  jmp protocol_nak
checked_window_valid:
  jsr protocol_ack
  lda cursor_x
  sta window_start_x
  lda #0
  sta buffer_index
checked_window_row_loop:
  jsr window_row_begin
  ldx buffer_index
checked_window_col_loop:
  lda MemoryStoreBuffer,x
  and #$7f
  jsr cell_put
  inx
  dec window_col
  bne checked_window_col_loop
  stx buffer_index
  inc cursor_y
  dec window_height
  bne checked_window_row_loop
  jmp window_done

protocol_checked_memory:
  jsr protocol_read_hex_byte
  sta MemoryStoreDestHi
  jsr protocol_read_hex_byte
  sta MemoryStoreDestLo
  jsr protocol_read_hex_byte
  sta MemoryStoreLength
  sta transfer_remaining
  lda #0
  sta checksum_calc
  jsr read_payload
  jsr protocol_read_hex_byte
  cmp checksum_calc
  beq checked_memory_valid
  jmp protocol_nak
checked_memory_valid:
  jsr memory_store_copy
  jmp protocol_ack

protocol_frame:
  jsr protocol_read_byte
  and #$7f
  sta frame_command
  sta checksum_calc
  jsr protocol_read_hex_byte
  sta frame_length
  sta transfer_remaining
  clc
  adc checksum_calc
  sta checksum_calc
  jsr read_payload
  jsr protocol_read_hex_byte
  cmp checksum_calc
  beq frame_valid
  jmp protocol_nak
frame_valid:
  jsr protocol_ack
  lda frame_command
  cmp #67
  beq frame_clear
  cmp #76
  beq frame_text
  rts
frame_clear:
  jmp clear_screen
frame_text:
  lda frame_length
  sta transfer_remaining
  lda #0
  sta buffer_index
frame_text_loop:
  ldx buffer_index              // print_char clobbers X and Y
  lda MemoryStoreBuffer,x
  and #$7f
  jsr print_char
  inc buffer_index
  dec transfer_remaining
  bne frame_text_loop
  rts

// Returns A = window_width * window_height (low byte).
compute_window_total:
  lda #0
  ldx window_height
compute_window_total_row:
  clc
  adc window_width
  dex
  bne compute_window_total_row
  rts

protocol_cursor_visibility:
  jsr protocol_read_byte
  and #$7f
  cmp #49
  beq protocol_cursor_visibility_on
  lda #0
  sta cursor_enabled
  jmp hide_cursor
protocol_cursor_visibility_on:
  lda #1
  sta cursor_enabled
  rts

.import source "scroll.asm"

protocol_memory_store:
  jsr protocol_read_hex_byte
  sta MemoryStoreDestHi
  jsr protocol_read_hex_byte
  sta MemoryStoreDestLo
  jsr protocol_read_hex_byte
  sta MemoryStoreLength
  sta transfer_remaining
  jsr read_payload              // checksum is accumulated but not used
  jmp memory_store_copy

// Common sprite parameter reader: reads 8 hex bytes into Sprite* variables.
sprite_read_common:
  jsr protocol_read_hex_byte
  sta SpriteId
  jsr protocol_read_hex_byte
  sta SpriteXHi
  jsr protocol_read_hex_byte
  sta SpriteXLo
  jsr protocol_read_hex_byte
  sta SpriteY
  jsr protocol_read_hex_byte
  sta SpriteColor
  jsr protocol_read_hex_byte
  sta SpritePointer
  jsr protocol_read_hex_byte
  sta SpriteVicBank
  jsr protocol_read_hex_byte
  sta SpriteEnabled
  rts

protocol_sprite_set:
  jsr sprite_read_common
  jsr sprite_set_vic_bank
  jsr sprite_set_pointer
  jsr sprite_set_color
  jsr sprite_set_position
  lda SpriteEnabled
  beq protocol_sprite_disable
  jmp sprite_enable
protocol_sprite_disable:
  jmp sprite_disable

// @ command: Lightweight batch sprite position set
// Format: 1 hex byte (sprite mask), followed by 3 hex bytes (XHi, XLo, Y) per active sprite
protocol_sprite_position:
  jsr protocol_read_hex_byte
  sta sprite_pos_mask
  lda #0
  sta sprite_pos_id

psp_loop:
  lda sprite_pos_mask
  beq psp_done

  lsr sprite_pos_mask
  bcc psp_next

  jsr protocol_read_hex_byte
  sta SpriteXHi
  jsr protocol_read_hex_byte
  sta SpriteXLo
  jsr protocol_read_hex_byte
  sta SpriteY

  lda sprite_pos_id
  sta SpriteId
  jsr sprite_set_position

psp_next:
  inc sprite_pos_id
  lda sprite_pos_id
  cmp #8
  bne psp_loop

psp_done:
  rts

sprite_pos_mask: .byte 0
sprite_pos_id:   .byte 0

// U command: Multicolor sprite set (extended Y with MC/expansion/priority/shared colors)
// Format: 12 hex bytes:
//   SpriteId, XHi, XLo, Y, Color, Pointer, VicBank, Enabled,
//   Flags (bit0=multicolor, bit1=expandY, bit2=expandX, bit3=priority),
//   SharedColor0, SharedColor1, (reserved/pad)
protocol_sprite_mc:
  jsr sprite_read_common
  jsr protocol_read_hex_byte
  // Flags byte: bit0=multicolor, bit1=expandY, bit2=expandX, bit3=priority
  pha
  and #$01
  sta SpriteMulticolorFlag
  pla
  pha
  lsr
  and #$01
  sta SpriteExpandYFlag
  pla
  pha
  lsr
  lsr
  and #$01
  sta SpriteExpandXFlag
  pla
  lsr
  lsr
  lsr
  and #$01
  sta SpritePriorityFlag
  jsr protocol_read_hex_byte
  sta SpriteSharedColor0
  jsr protocol_read_hex_byte
  sta SpriteSharedColor1
  jsr protocol_read_hex_byte
  // reserved - discard
  jmp sprite_set_full_mc

protocol_window:
  jsr read_clamp_width
  sta window_width

  jsr read_clamp_height
  sta window_height

  lda cursor_x
  sta window_start_x
protocol_window_row_loop:
  jsr window_row_begin
protocol_window_col_loop:
  jsr protocol_read_byte
  and #$7f
  jsr cell_put
  dec window_col
  bne protocol_window_col_loop
  inc cursor_y
  dec window_height
  bne protocol_window_row_loop
// Leave the cursor just right of the window, on the row below it.
window_done:
  lda window_start_x
  clc
  adc window_width
  sta cursor_x
  rts

protocol_colored_window:
  jsr protocol_read_hex_nibble
  and #$0f
  sta text_color
  jmp protocol_window

protocol_border:
  jsr read_clamp_width
  sta window_width

  jsr read_clamp_height
  sta border_height

  jsr protocol_read_hex_byte
  sta border_char_table+0
  jsr protocol_read_hex_byte
  sta border_char_table+1
  jsr protocol_read_hex_byte
  sta border_char_table+2
  jsr protocol_read_hex_byte
  sta border_char_table+3
  jsr protocol_read_hex_byte
  sta border_char_table+5
  jsr protocol_read_hex_byte
  sta border_char_table+6
  jsr protocol_read_hex_byte
  sta border_char_table+7
  jsr protocol_read_hex_byte
  sta border_char_table+8

  lda cursor_x
  sta window_start_x
  lda cursor_y
  sta border_start_y
  lda #0
  sta border_row
protocol_border_row_loop:
  jsr window_row_begin
  // X = table row: 0 = top edge, 3 = middle, 6 = bottom edge
  ldx #0
  lda border_row
  beq protocol_border_draw
  ldx #3
  clc
  adc #1
  cmp border_height
  bne protocol_border_draw
  ldx #6
protocol_border_draw:
  lda border_char_table,x       // left edge
  jsr cell_put
  dec window_col
  beq protocol_border_next_row  // one column wide: left edge only
protocol_border_mid:
  dec window_col
  beq protocol_border_right
  lda border_char_table+1,x
  jsr cell_put
  jmp protocol_border_mid
protocol_border_right:
  lda border_char_table+2,x
  jsr cell_put
protocol_border_next_row:
  inc cursor_y
  inc border_row
  lda border_row
  cmp border_height
  bne protocol_border_row_loop
  lda border_start_y            // cursor returns to the top-left corner
  sta cursor_y
  rts

// 9-byte table: [top-left, top-mid, top-right, mid-left, mid-mid, mid-right, bot-left, bot-mid, bot-right]
border_char_table:
  .byte $70, $40, $6e, $42, $20, $42, $6d, $40, $7d

protocol_save_buffer:
  jsr protocol_read_byte
  and #$7f
  cmp #49
  beq save_buffer_1_setup
  lda #>screen_buffer_0
  sta save_scr_p0+2
  lda #>(screen_buffer_0+$100)
  sta save_scr_p1+2
  lda #>(screen_buffer_0+$200)
  sta save_scr_p2+2
  lda #>(screen_buffer_0+$300)
  sta save_scr_p3+2
  lda #>color_buffer_0
  sta save_col_p0+2
  lda #>(color_buffer_0+$100)
  sta save_col_p1+2
  lda #>(color_buffer_0+$200)
  sta save_col_p2+2
  lda #>(color_buffer_0+$300)
  sta save_col_p3+2
  jmp save_buffer_exec
save_buffer_1_setup:
  lda #>screen_buffer_1
  sta save_scr_p0+2
  lda #>(screen_buffer_1+$100)
  sta save_scr_p1+2
  lda #>(screen_buffer_1+$200)
  sta save_scr_p2+2
  lda #>(screen_buffer_1+$300)
  sta save_scr_p3+2
  lda #>color_buffer_1
  sta save_col_p0+2
  lda #>(color_buffer_1+$100)
  sta save_col_p1+2
  lda #>(color_buffer_1+$200)
  sta save_col_p2+2
  lda #>(color_buffer_1+$300)
  sta save_col_p3+2
save_buffer_exec:
  // Point the screen-page source reads at the active screen base. Colour RAM
  // is fixed at $D800 and is never rebased.
  lda screen_base_hi
  sta save_src_p0+2
  clc
  adc #1
  sta save_src_p1+2
  clc
  adc #1
  sta save_src_p2+2
  clc
  adc #1
  sta save_src_p3+2
  ldx #0
save_buffer_page_loop:
save_src_p0:
  lda $0400,x
save_scr_p0: sta screen_buffer_0,x
save_src_p1:
  lda $0500,x
save_scr_p1: sta screen_buffer_0+$100,x
save_src_p2:
  lda $0600,x
save_scr_p2: sta screen_buffer_0+$200,x
  lda $d800,x
save_col_p0: sta color_buffer_0,x
  lda $d900,x
save_col_p1: sta color_buffer_0+$100,x
  lda $da00,x
save_col_p2: sta color_buffer_0+$200,x
  inx
  bne save_buffer_page_loop
  ldx #0
save_buffer_last_loop:
save_src_p3:
  lda $0700,x
save_scr_p3: sta screen_buffer_0+$300,x
  lda $db00,x
save_col_p3: sta color_buffer_0+$300,x
  inx
  cpx #232
  bne save_buffer_last_loop
  rts

protocol_restore_buffer:
  jsr protocol_read_byte
  and #$7f
  cmp #49
  beq restore_buffer_1_setup
  lda #>screen_buffer_0
  sta rest_scr_p0+2
  lda #>(screen_buffer_0+$100)
  sta rest_scr_p1+2
  lda #>(screen_buffer_0+$200)
  sta rest_scr_p2+2
  lda #>(screen_buffer_0+$300)
  sta rest_scr_p3+2
  lda #>color_buffer_0
  sta rest_col_p0+2
  lda #>(color_buffer_0+$100)
  sta rest_col_p1+2
  lda #>(color_buffer_0+$200)
  sta rest_col_p2+2
  lda #>(color_buffer_0+$300)
  sta rest_col_p3+2
  jmp restore_buffer_exec
restore_buffer_1_setup:
  lda #>screen_buffer_1
  sta rest_scr_p0+2
  lda #>(screen_buffer_1+$100)
  sta rest_scr_p1+2
  lda #>(screen_buffer_1+$200)
  sta rest_scr_p2+2
  lda #>(screen_buffer_1+$300)
  sta rest_scr_p3+2
  lda #>color_buffer_1
  sta rest_col_p0+2
  lda #>(color_buffer_1+$100)
  sta rest_col_p1+2
  lda #>(color_buffer_1+$200)
  sta rest_col_p2+2
  lda #>(color_buffer_1+$300)
  sta rest_col_p3+2
restore_buffer_exec:
  // Point the screen-page dest writes at the active screen base. Colour RAM
  // is fixed at $D800 and is never rebased.
  lda screen_base_hi
  sta rest_dst_p0+2
  clc
  adc #1
  sta rest_dst_p1+2
  clc
  adc #1
  sta rest_dst_p2+2
  clc
  adc #1
  sta rest_dst_p3+2
  ldx #0
restore_buffer_page_loop:
rest_scr_p0: lda screen_buffer_0,x
rest_dst_p0:
  sta $0400,x
rest_scr_p1: lda screen_buffer_0+$100,x
rest_dst_p1:
  sta $0500,x
rest_scr_p2: lda screen_buffer_0+$200,x
rest_dst_p2:
  sta $0600,x
rest_col_p0: lda color_buffer_0,x
  sta $d800,x
rest_col_p1: lda color_buffer_0+$100,x
  sta $d900,x
rest_col_p2: lda color_buffer_0+$200,x
  sta $da00,x
  inx
  bne restore_buffer_page_loop
  ldx #0
restore_buffer_last_loop:
rest_scr_p3: lda screen_buffer_0+$300,x
rest_dst_p3:
  sta $0700,x
rest_col_p3: lda color_buffer_0+$300,x
  sta $db00,x
  inx
  cpx #232
  bne restore_buffer_last_loop
  rts

protocol_read_hex_byte:
  jsr protocol_read_hex_nibble
  asl
  asl
  asl
  asl
  sta hex_temp
  jsr protocol_read_hex_nibble
  ora hex_temp
  rts

// Read A consecutive hex-byte args from the wire into temp_args+0..A-1.
// A = count (1..8). Loop state is held in memory because protocol_read_hex_byte
// (-> protocol_read_byte) clobbers A/X. Used by the soundbridge command wrappers to
// collapse repeated `jsr protocol_read_hex_byte / sta temp_args+N` blocks.
read_hex_args:
  sta read_args_n
  lda #0
  sta read_args_i
read_hex_args_loop:
  lda read_args_i
  cmp read_args_n
  beq read_hex_args_done
  jsr protocol_read_hex_byte
  ldx read_args_i
  sta temp_args,x
  inc read_args_i
  jmp read_hex_args_loop
read_hex_args_done:
  rts
read_args_n: .byte 0
read_args_i: .byte 0

// Decode one ASCII hex digit ('0'-'9' / 'A'-'F', uppercase) to a nibble in A.
// The wire only ever carries well-formed uppercase hex (SDK EncodeHexNibble),
// so a branchless adjust replaces the old digit/letter/clamp cascade:
//   '0'-'9' ($30-$39): carry clear after cmp #$3a -> straight to `and #$0f`.
//   'A'-'F' ($41-$46): carry set -> `sbc #$07` maps $41->$3a.. then `and #$0f`.
protocol_read_hex_nibble:
  jsr protocol_read_byte
  and #$7f
  cmp #$3a
  bcc protocol_hex_mask
  sbc #$07
protocol_hex_mask:
  and #$0f
  rts

// Read hex byte and clamp to 1..40 (screen width). Result in A.
read_clamp_width:
  jsr protocol_read_hex_byte
  beq clamp_to_one
  cmp #41
  bcc clamp_width_done
  lda #40
clamp_width_done:
  rts

// Read hex byte and clamp to 1..25 (screen height). Result in A.
read_clamp_height:
  jsr protocol_read_hex_byte
  beq clamp_to_one
  cmp #26
  bcc clamp_height_done
  lda #25
clamp_height_done:
  rts

clamp_to_one:
  lda #1
  rts

.import source "metatile.asm"
.import source "raster_split.asm"

// D command: Draw metatile window. All 22 args are ASCII hex pairs.
//   D mode mapPtrLo mapPtrHi mapW mapH metaPtrHi
//     tgtPtrLo tgtPtrHi stride winW winH x y offX offY fillChar
//     colorMode colorTgtLo colorTgtHi colorSrcLo colorSrcHi colorFill
// Tile data (map + metatile slot pages) is uploaded separately via the
// existing memory-store (M) or checked-memory (Z) commands. metaPtrHi is
// a page-aligned base; renderer expects N pages of 256 bytes each, one per
// metatile slot.
//
// Colour modes:
//   00 NONE - skip colour RAM writes (caller pre-paints)
//   01 FILL - every rendered cell + edge fill gets colorFill
//   02 MAP  - mode 1: per-cell colour map at colorSrcPtr (parallel to tile map)
//             modes 2/3: 256-byte colour-per-tileId table at colorSrcPtr
//
// Acks with 'A' after render completes.
protocol_draw_metatile:
  ldy #0                        // the config block is in wire order
protocol_draw_metatile_args:
  jsr protocol_read_hex_byte    // preserves Y
  sta MT_TileMode,y
  iny
  cpy #22
  bne protocol_draw_metatile_args
  jsr MT_RenderWindow
  jmp protocol_ack

// N command: VIC-II raster split.
// All 8 args are ASCII hex pairs (16 chars total after the 'N').
//   N enable splitLine topD011 topD016 topD018 botD011 botD016 botD018
// enable: 00 = disable, 01 = enable.
// All other params are always copied into RS_* config first; if enable=01
// RS_Enable is called (idempotent), else RS_Disable. Acks with 'A'.
protocol_raster_split:
  jsr protocol_read_hex_byte
  pha                          // hold enable flag
  jsr protocol_read_hex_byte
  sta RS_SplitLine
  jsr protocol_read_hex_byte
  sta RS_TopD011
  jsr protocol_read_hex_byte
  sta RS_TopD016
  jsr protocol_read_hex_byte
  sta RS_TopD018
  jsr protocol_read_hex_byte
  sta RS_BotD011
  jsr protocol_read_hex_byte
  sta RS_BotD016
  jsr protocol_read_hex_byte
  sta RS_BotD018
  pla
  beq protocol_rs_disable
  jsr RS_Enable
  jmp protocol_ack
protocol_rs_disable:
  jsr RS_Disable
  jmp protocol_ack

.const COPY_SRC_PTR = $f7
.const COPY_DEST_PTR = $f9

copy_len_hi: .byte 0
copy_len_lo: .byte 0

protocol_copy_memory:
  jsr protocol_read_hex_byte
  sta COPY_SRC_PTR+1
  jsr protocol_read_hex_byte
  sta COPY_SRC_PTR
  jsr protocol_read_hex_byte
  sta COPY_DEST_PTR+1
  jsr protocol_read_hex_byte
  sta COPY_DEST_PTR
  jsr protocol_read_hex_byte
  sta copy_len_hi
  jsr protocol_read_hex_byte
  sta copy_len_lo

  // Whole pages: absolute-indexed and unrolled x2 (12.5 cycles/byte instead of
  // 16). Bytes still move strictly in ascending order, so overlapping copies
  // behave exactly as before.
  lda copy_len_hi
  beq copy_remainder
  lda COPY_SRC_PTR
  sta copy_ld0+1
  sta copy_ld1+1
  lda COPY_DEST_PTR
  sta copy_st0+1
  sta copy_st1+1
  ldy #0
copy_page_loop:
  lda COPY_SRC_PTR+1
  sta copy_ld0+2
  sta copy_ld1+2
  lda COPY_DEST_PTR+1
  sta copy_st0+2
  sta copy_st1+2
copy_page_inner:
copy_ld0:
  lda $ffff,y
copy_st0:
  sta $ffff,y
  iny
copy_ld1:
  lda $ffff,y
copy_st1:
  sta $ffff,y
  iny
  bne copy_page_inner
  inc COPY_SRC_PTR+1
  inc COPY_DEST_PTR+1
  dec copy_len_hi
  bne copy_page_loop

copy_remainder:
  lda copy_len_lo
  beq copy_done
  ldy #0
copy_rem_inner:
  lda (COPY_SRC_PTR),y
  sta (COPY_DEST_PTR),y
  iny
  cpy copy_len_lo
  bne copy_rem_inner

copy_done:
  jmp protocol_ack

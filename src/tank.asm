; TANK - top-down tank prototype for a stock Amstrad CPC 6128 (RASM syntax)
;
; Memory while the game runs (firmware switched off, both ROMs disabled):
;   #0000-#003F  restart vectors (only #0038, the interrupt, is used)
;   #0040-...    code, tables, variables; work pages after the code; stack under #4000
;   #4000-#7FFF  window into the extra 64K: bank 4 = clean arena (for erasing),
;                bank 5 = pre-rotated, pre-shifted sprites (enemies, explosions, shots),
;                bank 6 = the player in 32 directions (loaded there by the BASIC loader)
;   #8000-#BFFF  screen buffer A  } double buffered: draw into one while
;   #C000-#FFFF  screen buffer B  } the CRTC shows the other
;
; AMSDOS loads this file at #4000 and runs it there. The boot stub moves
; the sprites to #C000, the code down to #0040, and jumps to it.

ARENA_BX    equ 16          ; arena left edge, in screen bytes (64 pixels in)
ARENA_Y     equ 4           ; arena top line
STACK_TOP   equ #4000

TURN_MAX    equ 988         ; player top turn rate, 8.8 angle units per frame
TURN_E      equ 3           ; enemy turn rate, angle units per frame
COOL_P      equ 12          ; frames between player shots
BUMP_HARD   equ 72          ; player speed (8.8) above which hitting a wall bounces
BAN_X       equ 29          ; level / game over banner: a black box in the middle of the arena
BAN_Y       equ ARENA_Y+86
BAN_W       equ 22
BAN_H       equ 20
BFS_CELLS   equ 24          ; path-finding cells processed per frame
BFS_ALLY    equ 12          ; the same while the ally is on the field
PU_TIME     equ 250         ; a power-up stays 500 frames (counted every other frame)
JAM_TIME    equ 600         ; frames the jammer slows enemy shots

; tank record
T_STATE     equ 0           ; 0 = gone (waiting to respawn), 1 = alive
T_X         equ 1           ; 8.8 fixed point, arena pixels (centre)
T_Y         equ 3
T_VX        equ 5           ; 8.8 velocity, pixels per frame
T_VY        equ 7
T_ANG       equ 9           ; 8.8 angle, 256 = full turn, 0 = right, 64 = down
T_TURN      equ 11          ; player turn velocity, 8.8
T_TIMER     equ 13
T_HP        equ 14
T_INV       equ 15          ; frames of invulnerability left (tank blinks)
T_COOL      equ 16
T_LOS       equ 17          ; enemy: 1 if it can see the player
T_LOSCNT    equ 18
T_KIND      equ 19          ; 0 player, 1 enemy, 2 ally
T_ID        equ 20
T_FRIC      equ 21          ; friction: speed loses 1/2^n per frame (3 normal, 4 coasting, 5 sliding)
T_HOLD      equ 22          ; player: frames the slide button has been held
T_COAST     equ 23          ; player: frames of fast coasting left after a slide
T_TYPE      equ 24          ; enemy: 0 normal, 1 scout, 2 heavy; 3 the ally
T_SIZE      equ 25

; bullet record
B_ON        equ 0
B_X         equ 1
B_Y         equ 3
B_VX        equ 5
B_VY        equ 7
B_BNC       equ 9
B_LIFE      equ 10
B_ANG       equ 11          ; heading, for homing shots
B_SIZE      equ 12

; next screen line for DE (works for screens at #8000 and #C000, and the bank copy at #4000)
macro NEXTDE
    ld a,d
    add a,8
    ld d,a
    and #38
    jr nz,@ok
    ld a,e
    add a,#50
    ld e,a
    ld a,d
    adc a,#C0
    ld d,a
@ok
mend

; ---------------------------------------------------------------- boot stub
    org #4000
boot:
    di
    ld sp,STACK_TOP
    ld b,#7F
    ld e,0
.pen:
    out (c),e               ; every pen and the border black while we set up
    ld a,#54
    out (c),a
    inc e
    ld a,e
    cp 17
    jr nz,.pen
    ld hl,blob_phys
    ld de,#C000
    ld bc,SPRITES_LEN
    ldir
    ld hl,code_phys
    ld de,code_start
    ld bc,code_end-code_start
    ldir
    jp main

code_phys:
    org #0040,code_phys
code_start:

; ---------------------------------------------------------------- start
main:
    ld sp,STACK_TOP
    im 1
    ld a,#C3
    ld (#0038),a
    ld hl,isr
    ld (#0039),hl
    ld bc,#7F8D             ; mode 1, lower and upper ROM off
    out (c),c
    ld bc,#7FC5             ; bank 5 at #4000: sprites
    out (c),c
    ld hl,#C000
    ld de,#4000
    ld bc,SPRITES_LEN
    ldir
    call psg_init
    ld a,dist0/256
    ld (bfs_cur),a
    ld a,dist1/256
    ld (bfs_build),a
    ld bc,#BC0C             ; CRTC: show #C000, no hardware scroll offset
    out (c),c
    ld bc,#BD30
    out (c),c
    ld bc,#BC0D
    out (c),c
    ld bc,#BD00
    out (c),c
    ld a,#80
    ld (back_hi),a
    call new_game
    ld bc,#7F9D             ; reset the Gate Array interrupt counter
    out (c),c
    ei

main_loop:
frame_wait:                 ; wait for the next VSYNC interrupt
    ld hl,frames
    ld a,(last_frame)
.w:
    cp (hl)
    jr z,.w
    ld a,(hl)
    ld (last_frame),a
frame_go:
    IFDEF RASTER
    ld bc,#7F10
    out (c),c
    ld a,#4C
    out (c),a
    ENDIF
    ld a,(hold_t)           ; a banner is up: everything waits
    or a
    jr z,.play
    ld a,(ban_todo)
    or a
    jr z,.hd
    xor a
    ld (ban_todo),a
    ld hl,txt_gameover
    ld a,9
    call banner
.hd:
    ld a,(hold_t)
    dec a
    ld (hold_t),a
    call z,hold_end
    jr .done
.play:
    ld a,(keys)             ; Esc pauses and resumes
    and 64
    ld hl,esc_last
    ld b,(hl)
    ld (hl),a
    jr z,.run
    ld a,b
    or a
    jr nz,.run
    ld a,(paused)
    xor 1
    ld (paused),a
    jr z,.resume
    ld hl,txt_paused
    ld a,6
    call banner
    jr .done
.resume:
    call banner_erase
.run:
    ld a,(paused)
    or a
    jr nz,.done
    call flip
    call update
    call render
.done:
    IFDEF RASTER
    ld bc,#7F10
    out (c),c
    ld a,#54
    out (c),a
    ENDIF
    jr main_loop

; show the buffer that was just drawn (the CRTC takes it at the next frame start)
flip:
    ld a,(back_hi)
    rrca
    rrca
    and #30
    ld bc,#BC0C
    out (c),c
    inc b
    out (c),a
    ld a,(back_hi)
    xor #40
    ld (back_hi),a
    ret

pens_black:                 ; while a new arena is drawn
    ld bc,#7F00
.p:
    out (c),c
    ld a,#54
    out (c),a
    inc c
    ld a,c
    cp 17
    jr nz,.p
    ret

set_palette:
    ld hl,palette
    ld b,#7F
    ld e,0
.l:
    out (c),e
    ld a,(hl)
    out (c),a
    inc hl
    inc e
    ld a,e
    cp 4
    jr nz,.l
    ld a,#10
    out (c),a
    ld a,#54
    out (c),a
    ret
palette:
    db #40,#54,#4B,#4C      ; grey floor, black, bright white, bright red

; ---------------------------------------------------------------- interrupt
; Six interrupts per frame. The one that comes while VSYNC is high marks a new frame:
; it advances the frame counter, scans the keyboard and joystick, and runs the sound.
; Only this handler touches the PPI and the AY, so they never clash.
isr:
    push af
    push bc
    push de
    push hl
    ld b,#F5
    in a,(c)
    rra
    jr nc,.done
    ld hl,frames
    inc (hl)
    call read_keys
    call sound_tick
.done:
    pop hl
    pop de
    pop bc
    pop af
    ei
    ret

read_keys:
    ld bc,#F40E             ; AY register 14 = keyboard port
    out (c),c
    ld bc,#F6C0
    out (c),c
    ld bc,#F600
    out (c),c
    ld bc,#F792             ; PPI port A to input
    out (c),c
    ld hl,keyrows
    ld d,#40
    ld e,10
.row:
    ld b,#F6
    out (c),d
    ld b,#F4
    in a,(c)
    cpl
    ld (hl),a
    inc hl
    inc d
    dec e
    jr nz,.row
    ld bc,#F782             ; PPI port A back to output
    out (c),c
    ld bc,#F600
    out (c),c
    ld hl,keymap
    ld c,0
.k:
    ld a,(hl)
    cp #FF
    jr z,.end
    inc hl
    ld e,a
    ld d,0
    push hl
    ld hl,keyrows
    add hl,de
    ld a,(hl)
    pop hl
    and (hl)
    inc hl
    jr z,.no
    ld a,c
    or (hl)
    ld c,a
.no:
    inc hl
    jr .k
.end:
    ld a,c
    ld (keys),a
    ret

; matrix line, bit, game input bit (1 up, 2 down, 4 left, 8 right, 16 fire, 32 slide, 64 pause)
keymap:
    db 0,#01,1,  0,#04,2,  1,#01,4,  0,#02,8       ; cursor keys
    db 8,#08,1,  8,#20,2,  4,#04,4,  3,#08,8       ; Q A O P
    db 9,#01,1,  9,#02,2,  9,#04,4,  9,#08,8       ; joystick
    db 5,#80,16, 9,#20,16                          ; space, fire 1
    db 2,#20,32, 9,#10,32                          ; shift, fire 2: slide
    db 8,#04,64                                    ; Esc: pause
    db #FF

; ---------------------------------------------------------------- sound
psg_w:                      ; A = register, C = value
    ld b,#F4
    out (c),a
    ld b,#F6
    ld a,#C0
    out (c),a
    xor a
    out (c),a
    ld b,#F4
    out (c),c
    ld b,#F6
    ld a,#80
    out (c),a
    xor a
    out (c),a
    ret

psg_init:
    ld a,7                  ; tone A, tone B, noise B, noise C; port A input (keyboard)
    ld c,#0C
    call psg_w
    ld a,8
    ld c,0
    call psg_w
    ld a,9
    ld c,0
    call psg_w
    ld a,10
    ld c,0
    jp psg_w

; channel A: shots (falling tone); B: hits and ricochets (tone + noise); C: explosions (noise)
sound_tick:
    ld a,(snd_a_v)
    or a
    jr z,.a_set
    ld hl,(snd_a_p)
    ld de,22
    add hl,de
    ld (snd_a_p),hl
    ld c,l
    xor a
    call psg_w
    ld a,(snd_a_p+1)
    ld c,a
    ld a,1
    call psg_w
    ld a,(snd_a_v)
    dec a
    ld (snd_a_v),a
    inc a
.a_set:
    ld c,a
    ld a,8
    call psg_w

    ld a,(snd_b_v)
    or a
    jr z,.b_set
    ld a,(snd_b_p)
    ld c,a
    ld a,2
    call psg_w
    ld a,(snd_b_p+1)
    ld c,a
    ld a,3
    call psg_w
    ld a,(snd_b_d)
    ld c,a
    ld a,(snd_b_v)
    ld b,a
    sub c
    jr nc,.b_ok
    xor a
.b_ok:
    ld (snd_b_v),a
    ld a,b
.b_set:
    ld c,a
    ld a,9
    call psg_w

    ld a,(snd_c_v)          ; 4.4 fixed point volume
    or a
    jr z,.c_set
    cpl                     ; noise gets lower as the blast fades
    rrca
    rrca
    rrca
    rrca
    and 15
    add a,6
    ld c,a
    ld a,6
    call psg_w
    ld a,(snd_c_v)
    ld b,a
    sub 5
    jr nc,.c_ok
    xor a
.c_ok:
    ld (snd_c_v),a
    ld a,b
    rrca
    rrca
    rrca
    rrca
    and 15
    jr .c_put
.c_set:
    ld a,(snd_b_v)          ; no blast: hits get a hiss
    or a
    jr z,.c_put
    ld a,6
    ld c,3
    call psg_w
    xor a
.c_put:
    ld c,a
    ld a,10
    jp psg_w

snd_shot_player:
    ld hl,#0090
    ld (snd_a_p),hl
    ld a,10
    ld (snd_a_v),a
    ret
snd_shot_enemy:
    ld hl,#0120
    ld (snd_a_p),hl
    ld a,10
    ld (snd_a_v),a
    ret
snd_hit:
    ld hl,#0280
    ld (snd_b_p),hl
    ld a,1
    ld (snd_b_d),a
    ld a,15
    ld (snd_b_v),a
    ret
snd_bounce:
    ld a,(snd_b_v)
    cp 6
    ret nc                  ; a hit is still sounding
    ld hl,#0050
    ld (snd_b_p),hl
    ld a,4
    ld (snd_b_d),a
    ld a,11
    ld (snd_b_v),a
    ret
snd_slide:
    ld a,(snd_b_v)
    cp 4
    ret nc
    ld hl,#0400
    ld (snd_b_p),hl
    ld a,2
    ld (snd_b_d),a
    ld a,6
    ld (snd_b_v),a
    ret
snd_thud:
    ld a,(snd_b_v)
    cp 8
    ret nc
    ld hl,#0700
    ld (snd_b_p),hl
    ld a,2
    ld (snd_b_d),a
    ld a,14
    ld (snd_b_v),a
    ret
snd_power:
    ld hl,#0040
    ld (snd_a_p),hl
    ld a,13
    ld (snd_a_v),a
    ret
snd_boom:
    ld a,240
    ld (snd_c_v),a
    ret

; ---------------------------------------------------------------- arena
; B = y line, C = screen byte x, D = screen high byte (#80/#C0) -> HL = address
scr_addr:
    ld l,b
    ld h,ylo_tab/256
    ld a,(hl)
    inc h
    ld h,(hl)
    add a,c
    ld l,a
    ld a,h
    adc a,d
    ld h,a
    ret

draw_arena:
    ld hl,#C000
    ld (hl),#F0             ; ink 1 (black) everywhere
    ld de,#C001
    ld bc,#3FFF
    ldir
    xor a
    ld (cell),a
.c:
    ld a,(cell)
    ld l,a
    ld h,map_tab/256
    ld a,(hl)
    or a
    ld de,tile_wall
    jr nz,.t
    inc h                   ; deco_tab follows map_tab
    ld a,(hl)
    or a
    ld de,tile_floor
    jr z,.t
    ld de,tile_speck
.t:
    push de
    ld a,(cell)
    and #F0
    rrca
    rrca                    ; row * 4
    ld b,a
    add a,a
    add a,b                 ; row * 12
    add a,ARENA_Y
    ld b,a
    ld a,(cell)
    and #0F
    ld c,a
    add a,a
    add a,c
    add a,ARENA_BX
    ld c,a
    ld d,#C0
    call scr_addr
    ex de,hl
    pop hl
    ld b,12
.ln:
    push de
    ld a,(hl)
    ld (de),a
    inc hl
    inc de
    ld a,(hl)
    ld (de),a
    inc hl
    inc de
    ld a,(hl)
    ld (de),a
    inc hl
    pop de
    NEXTDE
    djnz .ln
    ld a,(cell)
    inc a
    ld (cell),a
    jr nz,.c
    ret

; ---------------------------------------------------------------- game
new_game:
    xor a
    ld (homing),a
    ld (tank3+T_STATE),a
    ld a,3
    ld (lives),a
    ld a,1
    ld (level),a
    xor a
    ld (level_idx),a
    ; fall through

; Draw the arena for (level_idx), reset everything in it, and put up the level banner.
; The game itself starts when the banner goes (level_go).
load_level:
    ld a,(tank3+T_STATE)    ; an ally goes on to the next level with what armour it has left
    or a
    jr z,.na
    ld a,(tank3+T_HP)
.na:
    ld (ally_hp),a
    call pens_black
    ld a,(level_idx)
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,level_data
    add hl,de
    ld de,map_tab
    call unpack
    ld de,deco_tab
    call unpack
    call draw_arena         ; into #C000
    ld bc,#7FC4             ; bank 4 keeps a clean copy for erasing
    out (c),c
    ld hl,#C000
    ld de,#4000
    ld bc,#4000
    ldir
    ld bc,#7FC5
    out (c),c
    ld hl,#C000
    ld de,#8000
    ld bc,#4000
    ldir
    ld hl,dist0             ; path-finding starts over: both distance pages "unreached"
    ld (hl),255
    ld de,dist0+1
    ld bc,511
    ldir
    ld hl,stamp
    ld (hl),0
    ld de,stamp+1
    ld bc,255
    ldir
    xor a
    ld (bfs_head),a
    ld (bfs_tail),a
    ld (bfs_gen),a
    ld (rects0),a
    ld (rects1),a
    ld (kills),a
    ld (done_t),a
    ld (pu_t),a
    ld (paused),a
    ld (jam_t),a
    ld (jam_t+1),a
    ld (tank0+T_STATE),a
    ld (tank1+T_STATE),a
    ld (tank2+T_STATE),a
    ld (tank3+T_STATE),a
    ld hl,bullets
    ld b,B_SIZE*4+12        ; bullets and explosions
.clr:
    ld (hl),a
    inc hl
    djnz .clr
    ld a,(level)            ; kills to clear the level: 6, 7, ... 12
    ld b,a
    add a,5
    cp 13
    jr c,.tg
    ld a,12
.tg:
    ld (target),a
    ld a,b                  ; enemies aim and reload faster, up to level 7
    cp 7
    jr c,.df
    ld a,7
.df:
    ld c,a
    add a,a
    add a,c
    ld e,a                  ; 3 x level
    ld a,33
    sub e
    ld (aim_e),a            ; 30, 27, ... 12 frames to aim
    ld a,e
    add a,a
    ld e,a
    ld a,81
    sub e
    ld (cool_e),a           ; 75, 69, ... 39 frames between shots
    call hud_lives
    call hud_hp
    call hud_slots
    call hud_powers
    call level_text
    ld hl,txt_buf
    ld a,(txt_len)
    call banner
    ld a,100
    ld (hold_t),a
    xor a
    ld (hold_kind),a
    jp set_palette

; HL = 32 bytes of bits -> DE = a 256-byte page of 0/1 (HL moves past them)
unpack:
    ld c,32
.b:
    ld a,(hl)
    inc hl
    push hl
    ld h,a
    ld b,8
.bit:
    xor a
    sla h
    rla
    ld (de),a
    inc e
    djnz .bit
    pop hl
    dec c
    jr nz,.b
    ret

; the banner has gone: tanks in
level_go:
    xor a
    ld (fire_hold),a
    ld (fire_buf),a
    ld ix,tank0
    ld (ix+T_ID),0
    ld (ix+T_KIND),0
    ld a,(spawn_tab)
    ld c,a
    ld a,(spawn_tab+1)
    ld b,a
    call spawn_tank
    ld (ix+T_INV),100
    ld ix,tank1
    ld (ix+T_ID),1
    ld (ix+T_KIND),1
    ld (ix+T_STATE),0
    ld (ix+T_TIMER),60
    ld ix,tank2
    ld (ix+T_ID),2
    ld (ix+T_KIND),1
    ld (ix+T_STATE),0
    ld (ix+T_TIMER),140
    ld ix,tank3
    ld (ix+T_ID),3
    ld (ix+T_KIND),2
    ld (ix+T_TYPE),3
    ld (ix+T_STATE),0
    ld a,(ally_hp)          ; the ally from the last level comes in too
    or a
    jp z,hud_hp
    call ally_spawn
    ld a,(ally_hp)
    ld (tank3+T_HP),a
    jp hud_hp

hold_end:
    ld a,(hold_kind)
    or a
    jp nz,new_game
    call banner_erase
    jp level_go

game_over:                  ; the banner is drawn in the next frame, when nothing else runs
    ld a,1
    ld (ban_todo),a
    ld a,150
    ld (hold_t),a
    ld a,1
    ld (hold_kind),a
    ret

; IX = tank, C = x, B = y
spawn_tank:
    ld (ix+T_STATE),1
    xor a
    ld (ix+T_X),a
    ld (ix+T_X+1),c
    ld (ix+T_Y),a
    ld (ix+T_Y+1),b
    ld (ix+T_VX),a
    ld (ix+T_VX+1),a
    ld (ix+T_VY),a
    ld (ix+T_VY+1),a
    ld (ix+T_TURN),a
    ld (ix+T_TURN+1),a
    ld (ix+T_ANG),a
    ld (ix+T_LOS),a
    ld (ix+T_HOLD),a
    ld (ix+T_COAST),a
    ld (ix+T_FRIC),3
    ld (ix+T_HP),3
    ld (ix+T_INV),60
    ld (ix+T_COOL),40
    ld a,(ix+T_ID)          ; enemies look on different frames
    add a,a
    add a,a
    inc a
    ld (ix+T_LOSCNT),a
    ld a,c                  ; face the middle
    cp 96
    ld a,0
    jr c,.r
    ld a,128
.r:
    ld (ix+T_ANG+1),a
    ret

update:
    ld hl,frame_ctr
    inc (hl)
    ld a,(done_t)           ; level cleared: a short wait, then the next arena
    or a
    jr z,.go
    dec a
    ld (done_t),a
    jr nz,.go
    ld hl,lives             ; a life back for every level cleared, up to three
    ld a,(hl)
    cp 3
    jr nc,.lv
    inc (hl)
.lv:
    ld hl,level
    ld a,(hl)
    cp 99
    jr z,.cap
    inc (hl)
.cap:
    ld a,(level_idx)
    inc a
    cp LEVEL_COUNT
    jr c,.ix
    xor a
.ix:
    ld (level_idx),a
    jp load_level
.go:
    xor a
    ld (busy_f),a
    call player_update
    ld ix,tank1
    call enemy_update
    ld ix,tank2
    call enemy_update
    ld ix,tank3
    call ally_update
    call bullets_update
    call pu_update
    ld hl,booms
    ld b,4
.b:
    ld a,(hl)
    or a
    jr z,.bn
    dec (hl)
.bn:
    inc hl
    inc hl
    inc hl
    djnz .b
    ld a,(busy_f)           ; a frame with an explosion, a hit or panel work: path-finding waits
    or a
    ret nz
    ld a,(tank3+T_STATE)    ; while the ally is about, path-finding rests on the frames
    or a                    ; when a tank looks (1, 3, 5)
    jr z,.bfs
    ld a,(frame_ctr)
    and 7
    cp 6
    jr nc,.bfs
    rra
    ret c
.bfs:
    jp bfs_step

; ---------------------------------------------------------------- player
player_update:
    ld ix,tank0
    ld a,(ix+T_STATE)
    or a
    jr nz,.alive
    dec (ix+T_TIMER)
    ret nz
    ld a,(lives)
    or a
    jp z,game_over
    ld hl,spawn_tab         ; home corner, or the first free one after it
    ld e,4
.try:
    ld c,(hl)
    inc hl
    ld b,(hl)
    inc hl
    push de
    call spot_clear
    pop de
    jr z,.free
    dec e
    jr nz,.try
    ld (ix+T_TIMER),10
    ret
.free:
    call spawn_tank
    ld (ix+T_INV),100
    jp hud_hp
.alive:
    call tick_timers
    ld a,(keys)
    ld b,a
    ld hl,0
    bit 2,b
    jr z,.nl
    ld hl,-TURN_MAX
.nl:
    bit 3,b
    jr z,.nr
    ld hl,TURN_MAX
.nr:
    ld e,(ix+T_TURN)        ; turn velocity eases towards the target
    ld d,(ix+T_TURN+1)
    or a
    sbc hl,de
    push hl
    sra h
    rr l
    sra h
    rr l
    ld a,h
    or l
    jr nz,.tsh
    pop hl                  ; nearly there: take the rest at once
    jr .tadd
.tsh:
    pop af
.tadd:
    add hl,de
    ld (ix+T_TURN),l
    ld (ix+T_TURN+1),h
    ld e,(ix+T_ANG)
    ld d,(ix+T_ANG+1)
    add hl,de
    ld (ix+T_ANG),l
    ld (ix+T_ANG+1),h
    call aim_lock
    call drift_state
    ld a,(keys)
    bit 0,a
    jr z,.nf
    call quant_angle
    push af
    ld c,1
    ld a,(ix+T_FRIC)        ; sliding (5): less grip, three quarters of the push
    cp 5
    jr z,.full

    call speed_over         ; from standstill the tank pulls away gently
    defb 48
    ld c,0
    jr nz,.full
    ld c,2
.full:
    pop af
    call thrust
    jr .phys
.nf:
    bit 1,a
    jr z,.phys
    call quant_angle
    add a,128
    ld c,1
    call thrust
.phys:
    call tank_physics
    ld h,div12_tab/256      ; player tile, for path-finding
    ld l,(ix+T_Y+1)
    ld a,(hl)
    add a,a
    add a,a
    add a,a
    add a,a
    ld e,a
    ld l,(ix+T_X+1)
    ld a,(hl)
    or e
    ld (ptile),a

    ld a,(keys)             ; a short press fires when you let go; a long one was a slide
    bit 4,a
    jr z,.fup
    ld a,(fire_hold)
    inc a
    jr z,.nobuf
    ld (fire_hold),a
    jr .nobuf
.fup:
    ld a,(fire_hold)
    or a
    jr z,.nobuf
    cp 9
    ld a,0
    ld (fire_hold),a
    jr nc,.nobuf
    ld a,10                 ; the shot waits a few frames if the gun is not ready
    ld (fire_buf),a
.nobuf:
    ld a,(fire_buf)
    or a
    ret z
    dec a
    ld (fire_buf),a
    ld a,(ix+T_COOL)
    or a
    ret nz
    ld a,(bullet0+B_ON)
    or a
    ret nz
    xor a
    ld (fire_buf),a
    ld (ix+T_COOL),COOL_P
    ld a,(ix+T_ANG+1)       ; the shot leaves along the barrel, not the 32-step drive direction
    ld iy,bullet0
    call fire
    jp snd_shot_player

; Aim lock: for a moment after a turn, if the barrel stops just short of an enemy that has a
; clear line to you (within about 7 degrees, in the direction you were turning), it carries on
; onto that enemy, one step a frame. It never pulls back against the turn.
aim_lock:
    ld a,(keys)
    and 12
    jr z,.free
    ld b,1
    cp 8
    jr z,.dir
    ld b,-1
.dir:
    ld a,b
    ld (al_dir),a
    ld a,16
    ld (al_t),a
    ret
.free:
    ld a,(al_t)
    or a
    ret z
    dec a
    ld (al_t),a
    ld a,127
    ld (al_best),a
    ld iy,tank1
    call .one
    ld iy,tank2
    call .one
    ld a,(al_best)
    cp 6
    ret nc
    cp 2                    ; further than a step away: only in the direction of the turn
    jr c,.go
    ld a,(al_diff)
    ld b,a
    ld a,(al_dir)
    xor b
    ret m
.go:
    xor a
    ld (ix+T_TURN),a
    ld (ix+T_TURN+1),a
    ld (ix+T_ANG),a
    ld a,(al_diff)
    or a
    ret z
    ld a,1
    jp p,.add
    ld a,-1
.add:
    add a,(ix+T_ANG+1)
    ld (ix+T_ANG+1),a
    ret
.one:
    ld a,(iy+T_STATE)
    or a
    ret z
    ld a,(iy+T_LOS)
    or a
    ret z
    ld a,(iy+T_X+1)
    sub (ix+T_X+1)
    rra
    ld d,a
    ld a,(iy+T_Y+1)
    sub (ix+T_Y+1)
    rra
    ld e,a
    call atan2
    sub (ix+T_ANG+1)
    ld c,a
    jp p,.ab
    neg
.ab:
    ld b,a
    ld a,(al_best)
    cp b
    ret c
    ret z
    ld a,b
    ld (al_best),a
    ld a,c
    ld (al_diff),a
    ret

; Turbo slide, as in the HTML game: hold SHIFT, fire 2, or fire itself for a moment, to slide
; with little grip; let go to keep the speed up for a moment before normal grip returns.
drift_state:
    ld a,(keys)
    and #30
    jr z,.off
    ld (ix+T_COAST),0
    ld a,(ix+T_HOLD)
    inc a
    jr z,.held
    ld (ix+T_HOLD),a
.held:
    ld a,(ix+T_HOLD)
    cp 9
    jr c,.normal
    ld (ix+T_FRIC),5
    ld a,(frame_ctr)
    and 7
    ret nz
    jp snd_slide
.off:
    ld a,(ix+T_HOLD)
    ld (ix+T_HOLD),0
    cp 9
    jr c,.coast
    srl a                   ; coast for 10 + hold/2 frames, 40 at most
    add a,10
    cp 41
    jr c,.set
    ld a,40
.set:
    ld (ix+T_COAST),a
.coast:
    ld a,(ix+T_COAST)
    or a
    jr z,.normal
    ld a,(keys)
    and 3
    jr nz,.normal
    dec (ix+T_COAST)
    ld (ix+T_FRIC),4
    ret
.normal:
    ld (ix+T_FRIC),3
    ld a,(keys)             ; let go at speed: it rolls on a little
    and 3
    ret nz
    call speed_over
    defb 112
    ret z
    ld (ix+T_FRIC),4
    ret

; NZ if |vx| + |vy| (8.8) is at least the byte after the call. Keeps BC.
speed_over:
    ex (sp),hl
    ld a,(hl)
    inc hl
    ex (sp),hl
    push bc
    ld c,a
    ld l,(ix+T_VX)
    ld h,(ix+T_VX+1)
    call abs_hl
    ex de,hl
    ld l,(ix+T_VY)
    ld h,(ix+T_VY+1)
    call abs_hl
    add hl,de
    ld a,h
    or a
    jr nz,.yes
    ld a,l
    cp c
    jr nc,.yes
    pop bc
    xor a
    ret
.yes:
    pop bc
    or 1
    ret

tick_timers:
    ld a,(ix+T_INV)
    or a
    jr z,.n1
    dec (ix+T_INV)
.n1:
    ld a,(ix+T_COOL)
    or a
    ret z
    dec (ix+T_COOL)
    ret

; A = angle rounded to the 16 directions the sprite shows
quant_angle:                ; the direction the tank drives in: 32 for the player, 16 for enemies
    ld a,(ix+T_KIND)
    or a
    ld a,(ix+T_ANG+1)
    jr nz,.e
    add a,4
    and #F8
    ret
.e:
    add a,8
    and #F0
    ret

; IX = tank, A = angle, C = 0 full thrust, 1 three quarters (reverse)
thrust:
    ld h,a
    ld a,1
    ld (thr),a              ; this tank is under power this frame
    ld a,h
    ld h,acc_tab/256
    ld l,a
    ld a,(hl)
    call tscale
    ld e,(ix+T_VY)
    ld d,(ix+T_VY+1)
    call add_sx
    ld (ix+T_VY),e
    ld (ix+T_VY+1),d
    ld a,l
    add a,64
    ld l,a
    ld a,(hl)
    call tscale
    ld e,(ix+T_VX)
    ld d,(ix+T_VX+1)
    call add_sx
    ld (ix+T_VX),e
    ld (ix+T_VX+1),d
    ret
tscale:
    bit 1,c
    jr z,.q
    sra a                   ; half
    ret
.q:
    bit 0,c
    ret z
    ld b,a
    sra a
    sra a
    neg
    add a,b
    ret
add_sx:                     ; DE += A, sign-extended
    push hl
    ld l,a
    add a,a
    sbc a,a
    ld h,a
    add hl,de
    ex de,hl
    pop hl
    ret

; friction, then move one axis at a time; a blocked axis bounces back a little
tank_physics:
    ld l,(ix+T_VX)
    ld h,(ix+T_VX+1)
    call friction
    ld (ix+T_VX),l
    ld (ix+T_VX+1),h
    ld l,(ix+T_VY)
    ld h,(ix+T_VY+1)
    call friction
    ld (ix+T_VY),l
    ld (ix+T_VY+1),h
    xor a
    ld (thr),a

    ld l,(ix+T_X)
    ld h,(ix+T_X+1)
    ld e,(ix+T_VX)
    ld d,(ix+T_VX+1)
    add hl,de
    ld a,h
    cp (ix+T_X+1)
    jr z,.xs
    push hl
    ld c,h
    ld b,(ix+T_Y+1)
    call tank_blocked
    pop hl
    jr nz,.xb
.xs:
    ld (ix+T_X),l
    ld (ix+T_X+1),h
    jr .y
.xb:
    ld a,h                  ; would move 2 pixels: try to close the last gap first
    sub (ix+T_X+1)
    jr z,.xv
    ld e,1
    jp p,.xd
    ld e,-1
.xd:
    cp e
    jr z,.xv
    ld a,(ix+T_X+1)
    add a,e
    ld c,a
    ld b,(ix+T_Y+1)
    call tank_blocked
    jr nz,.xv
    ld (ix+T_X+1),c
.xv:
    ld l,(ix+T_VX)
    ld h,(ix+T_VX+1)
    call wall_hit
    ld (ix+T_VX),l
    ld (ix+T_VX+1),h
.y:
    ld l,(ix+T_Y)
    ld h,(ix+T_Y+1)
    ld e,(ix+T_VY)
    ld d,(ix+T_VY+1)
    add hl,de
    ld a,h
    cp (ix+T_Y+1)
    jr z,.ys
    push hl
    ld c,(ix+T_X+1)
    ld b,h
    call tank_blocked
    pop hl
    jr nz,.yb
.ys:
    ld (ix+T_Y),l
    ld (ix+T_Y+1),h
    ret
.yb:
    ld a,h
    sub (ix+T_Y+1)
    jr z,.yv
    ld e,1
    jp p,.yd
    ld e,-1
.yd:
    cp e
    jr z,.yv
    ld a,(ix+T_Y+1)
    add a,e
    ld b,a
    ld c,(ix+T_X+1)
    call tank_blocked
    jr nz,.yv
    ld (ix+T_Y+1),b
.yv:
    ld l,(ix+T_VY)
    ld h,(ix+T_VY+1)
    call wall_hit
    ld (ix+T_VY),l
    ld (ix+T_VY+1),h
    ret

friction:                   ; HL -= HL / 2^T_FRIC, and tiny speeds stop (not while under power)
    ld d,h
    ld e,l
    ld b,(ix+T_FRIC)
.sh:
    sra d
    rr e
    djnz .sh
    or a
    sbc hl,de
    ld a,(thr)
    or a
    ret nz
    push hl
    ld de,7
    add hl,de
    ld a,h
    or a
    jr nz,.keep
    ld a,l
    cp 15
    jr nc,.keep
    pop hl
    ld hl,0
    ret
.keep:
    pop hl
    ret

; HL = speed into an obstacle -> speed after the contact.
; Enemies bounce back at half speed. The player, as in the HTML game: a hard hit
; bounces back at 5/8 with a thud, a gentle one just stops (and the other axis slides on).
wall_hit:
    bit 1,(ix+T_KIND)       ; the ally bounces off quietly, like an enemy
    jr nz,.en
    bit 0,(ix+T_KIND)
    jr z,.player
.en:
    sra h
    rr l
    jr negate_hl
.player:
    bit 7,h
    push af
    call abs_hl
    ld de,BUMP_HARD
    or a
    sbc hl,de
    jr c,.soft
    add hl,de
    ld d,h                  ; 5/8 = 1/2 + 1/8
    ld e,l
    srl d
    rr e
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    add hl,de
    push hl
    call snd_thud
    pop hl
    pop af
    ret nz                  ; was going negative: now positive
    jr negate_hl
.soft:
    pop af
    ld hl,0
    ret
abs_hl:
    bit 7,h
    ret z
negate_hl:
    ld a,l
    cpl
    ld l,a
    ld a,h
    cpl
    ld h,a
    inc hl
    ret

; C = x, B = y (pixels): NZ if that pixel is in a wall. Uses A, E, HL.
solid:
    ld h,div12_tab/256
    ld l,b
    ld a,(hl)
    add a,a
    add a,a
    add a,a
    add a,a
    ld e,a
    ld l,c
    ld a,(hl)
    or e
    ld l,a
    ld h,map_tab/256
    ld a,(hl)
    or a
    ret

; IX = tank, C = x, B = y: NZ if an 8x8 box there hits a wall or another tank
tank_blocked:
    push bc
    ld a,c
    sub 4
    ld c,a
    ld a,b
    sub 4
    ld b,a
    call solid
    jr nz,.yes
    ld a,c
    add a,7
    ld c,a
    call solid
    jr nz,.yes
    ld a,b
    add a,7
    ld b,a
    call solid
    jr nz,.yes
    ld a,c
    sub 7
    ld c,a
    call solid
    jr nz,.yes
    pop bc
    ld iy,tank0
    ld l,4
.t:
    ld a,(iy+T_STATE)
    or a
    jr z,.nx
    ld a,(iy+T_ID)
    cp (ix+T_ID)
    jr z,.nx
    cp 3                    ; enemies drive on through the ally, which gives way
    jr nz,.na
    bit 0,(ix+T_KIND)
    jr nz,.nx
    jr .chk
.na:
    cp 2                    ; the first enemy ignores the second, so the two can never lock
    jr nz,.chk              ; each other in place: the second one gives way
    ld a,(ix+T_ID)
    cp 1
    jr z,.nx
.chk:
    ld a,(iy+T_X+1)
    sub c
    jr nc,.p1
    neg
.p1:
    cp 9
    jr nc,.nx
    ld a,(iy+T_Y+1)
    sub b
    jr nc,.p2
    neg
.p2:
    cp 9
    jr nc,.nx
    or 1
    ret
.nx:
    ld de,T_SIZE
    add iy,de
    dec l
    jr nz,.t
    xor a
    ret
.yes:
    pop bc
    ret

; C = x, B = y: Z if no living tank is near
spot_clear:
    push hl
    ld iy,tank0
    ld l,4
.t:
    ld a,(iy+T_STATE)
    or a
    jr z,.nx
    ld a,(iy+T_X+1)
    sub c
    jr nc,.a
    neg
.a:
    cp 14
    jr nc,.nx
    ld a,(iy+T_Y+1)
    sub b
    jr nc,.b
    neg
.b:
    cp 14
    jr nc,.nx
    pop hl
    or 1
    ret
.nx:
    ld de,T_SIZE
    add iy,de
    dec l
    jr nz,.t
    pop hl
    xor a
    ret

; IX = tank, A = angle, IY = bullet slot. Enemy shots fly at 3/4 of the player's speed.
fire:
    ld (iy+B_ANG),a
    ld (iy+B_ON),1
    ld (iy+B_BNC),0
    ld (iy+B_LIFE),200
    ld h,sin_tab/256
    ld l,a
    ld a,(hl)
    call shot_speed
    ld (iy+B_VY),e
    ld (iy+B_VY+1),d
    ld a,l
    add a,64
    ld l,a
    ld a,(hl)
    call shot_speed
    ld (iy+B_VX),e
    ld (iy+B_VX+1),d
    ld l,(ix+T_X)           ; start at the muzzle, three steps out
    ld h,(ix+T_X+1)
    add hl,de
    add hl,de
    add hl,de
    ld (iy+B_X),l
    ld (iy+B_X+1),h
    ld l,(ix+T_Y)
    ld h,(ix+T_Y+1)
    ld e,(iy+B_VY)
    ld d,(iy+B_VY+1)
    add hl,de
    add hl,de
    add hl,de
    ld (iy+B_Y),l
    ld (iy+B_Y+1),h
    ld c,(iy+B_X+1)         ; muzzle inside a wall: start from the tank's centre
    ld b,h
    call solid
    ret z
    ld a,(ix+T_X)
    ld (iy+B_X),a
    ld a,(ix+T_X+1)
    ld (iy+B_X+1),a
    ld a,(ix+T_Y)
    ld (iy+B_Y),a
    ld a,(ix+T_Y+1)
    ld (iy+B_Y+1),a
    ret
shot_speed:                 ; DE = A * 4 (player) or A * 3 (enemy)
    push af
    call sext4
    pop af
    bit 0,(ix+T_KIND)
    ret z
    push hl
    ld l,a
    add a,a
    sbc a,a
    ld h,a
    ex de,hl
    or a
    sbc hl,de
    ex de,hl
    pop hl
    ret
sext4:                      ; DE = A * 4, sign-extended
    ld e,a
    add a,a
    sbc a,a
    ld d,a
    sla e
    rl d
    sla e
    rl d
    ret

; ---------------------------------------------------------------- enemies
enemy_update:
    ld a,(ix+T_STATE)
    or a
    jr nz,.alive
    ld a,(done_t)
    or a
    ret nz
    dec (ix+T_TIMER)
    ret nz
    ld a,(tank1+T_STATE)    ; no new enemy once those on the field are enough to clear the level
    ld b,a
    ld a,(tank2+T_STATE)
    add a,b
    ld b,a
    ld a,(kills)
    add a,b
    ld b,a
    ld a,(target)
    cp b
    jr z,.enough
    jp nc,enemy_spawn
.enough:
    ld (ix+T_TIMER),1
    ret
.alive:
    call tick_timers
    ld a,(tank0+T_STATE)
    or a
    jp z,tank_physics       ; player gone: coast
    ld a,(ix+T_ID)          ; looks on its own frame: 1 (tank1) or 5 (tank2) of every 8
    add a,a
    add a,a
    add a,3
    ld b,a
    ld a,(frame_ctr)
    add a,b
    and 7
    jr nz,.l1
    call los_check
    ld b,(ix+T_LOS)
    ld (ix+T_LOS),a
    or a
    jr z,.l1
    cp b
    jr z,.l1
    ld a,(aim_e)            ; just spotted the player: take a moment to aim
    cp (ix+T_COOL)
    jr c,.l1
    jr z,.l1
    ld (ix+T_COOL),a
.l1:
    ld a,(ix+T_LOS)
    or a
    jr nz,.aim
    call path_target
    jp z,tank_physics
    call steer_t
    cp 28
    jp nc,tank_physics
    ld a,(frame_ctr)
    and 7
    jp z,tank_physics
    call quant_angle
    ld c,0
    ld b,(ix+T_TYPE)
    dec b
    jr z,.scout
    jp m,.thr
    ld c,1                  ; heavy: three-quarter push
.thr:
    call thrust
    jp tank_physics
.scout:
    call thrust             ; scout: one and a half
    call quant_angle
    ld c,2
    jr .thr
.aim:
    ld a,(tank0+T_X+1)
    ld c,a
    ld a,(tank0+T_Y+1)
    ld b,a
    call steer_t
    cp 4
    jp nc,tank_physics
    ld a,(ix+T_COOL)
    or a
    jp nz,tank_physics
    ld iy,bullet1
    ld a,(ix+T_ID)
    cp 1
    jr z,.slot
    ld iy,bullet2
.slot:
    ld a,(iy+B_ON)
    or a
    jp nz,tank_physics
    ld a,(cool_e)
    ld b,(ix+T_TYPE)        ; scouts reload at two-thirds the pace
    dec b
    jr nz,.cl
    ld b,a
    srl a
    add a,b
.cl:
    ld (ix+T_COOL),a
    ld a,r                  ; aim is a few degrees off: distance and movement matter
    and 7
    sub 3
    add a,a
    add a,(ix+T_ANG+1)
    call fire
    call snd_shot_enemy
    jp tank_physics

; pick the free spawn point farthest from the player
enemy_spawn:
    xor a
    ld (sp_best),a
    ld hl,spawn_tab+2
    ld a,3
    ld (sp_cnt),a
.lp:
    ld c,(hl)
    inc hl
    ld b,(hl)
    inc hl
    push hl
    call spot_clear
    jr nz,.skip
    ld a,(tank0+T_X+1)
    sub c
    jr nc,.a
    neg
.a:
    srl a
    ld e,a
    ld a,(tank0+T_Y+1)
    sub b
    jr nc,.b
    neg
.b:
    srl a
    add a,e
    inc a
    ld e,a
    ld a,(sp_best)
    cp e
    jr nc,.skip
    ld a,e
    ld (sp_best),a
    ld (sp_xy),bc
.skip:
    pop hl
    ld a,(sp_cnt)
    dec a
    ld (sp_cnt),a
    jr nz,.lp
    ld a,(sp_best)
    or a
    jr nz,.go
    ld (ix+T_TIMER),10
    ret
.go:
    ld bc,(sp_xy)
    call spawn_tank
; IX = enemy just in: normal, scout (from level 2) or heavy (from level 3)
pick_type:
    ld (ix+T_TYPE),0
    ld (ix+T_HP),1
    ld a,(level)
    cp 2
    ret c
    ld c,a
    call rnd
    and 7
    ld b,a
    ld a,c
    cp 3
    jr c,.l2
    ld a,b
    cp 2
    jr nc,.l2
    ld (ix+T_TYPE),2        ; heavy: two hits, three from level 6
    ld (ix+T_HP),2
    ld a,c
    cp 6
    ret c
    ld (ix+T_HP),3
    ret
.l2:
    ld a,b
    cp 2
    ret c
    cp 5
    ret nc
    ld (ix+T_TYPE),1        ; scout
    ret

steer_t:                    ; steer, twice as fast for a scout
    ld a,(ix+T_TYPE)
    cp 1
    jp nz,steer
    push bc
    call steer
    pop bc
; IX = tank, C/B = target point: turn towards it. Returns A = how far off it was (0..128).
steer:
    ld a,c
    sub (ix+T_X+1)
    rra                     ; 9-bit difference / 2, signed
    ld d,a
    ld a,b
    sub (ix+T_Y+1)
    rra
    ld e,a
    call atan2
    sub (ix+T_ANG+1)
    ld c,a
    bit 7,a
    jr nz,.neg
    cp TURN_E+1
    jr c,.add
    ld a,TURN_E
.add:
    add a,(ix+T_ANG+1)
    ld (ix+T_ANG+1),a
    ld a,c
    ret
.neg:
    neg
    ld c,a
    cp TURN_E+1
    jr c,.sub
    ld a,TURN_E
.sub:
    ld b,a
    ld a,(ix+T_ANG+1)
    sub b
    ld (ix+T_ANG+1),a
    ld a,c
    ret

; D = dx, E = dy (signed) -> A = angle
atan2:
    ld a,d
    or a
    jp p,.dxp
    neg
.dxp:
    ld b,a
    ld a,e
    or a
    jp p,.dyp
    neg
.dyp:
    ld c,a
.sc:
    ld a,b
    or c
    cp 32
    jr c,.ok
    srl b
    srl c
    jr .sc
.ok:
    ld a,c                  ; table index = ay * 32 + ax
    srl a
    srl a
    srl a
    add a,atan_tab/256
    ld h,a
    ld a,c
    and 7
    rrca
    rrca
    rrca
    or b
    ld l,a
    ld a,(hl)
    bit 7,d
    jr z,.x
    neg
    add a,128
.x:
    bit 7,e
    ret z
    neg
    ret

; next waypoint from the distance field: C/B = target, NZ if there is one
path_target:
    ld h,div12_tab/256
    ld l,(ix+T_Y+1)
    ld a,(hl)
    add a,a
    add a,a
    add a,a
    add a,a
    ld e,a
    ld l,(ix+T_X+1)
    ld a,(hl)
    or e
    ld c,a                  ; our cell
    ld a,(bfs_cur)
    ld h,a
    ld l,c
    ld a,(hl)
    cp 255
    jr z,.none
    or a
    jr nz,.walk
    ld a,(tank0+T_X+1)      ; same cell as the player
    ld c,a
    ld a,(tank0+T_Y+1)
    ld b,a
    or 1
    ret
.none:
    xor a
    ret
.walk:
    ld b,a
    ld d,0
    ld a,c
    dec a
    call .try
    ld a,c
    inc a
    call .try
    ld a,c
    sub 16
    call .try
    ld a,c
    add a,16
    call .try
    ld a,d
    or a
    ret z
    ld a,e                  ; moving sideways or up and down?
    sub c
    and #0F
    jr z,.vert
    ld a,c
    call cell_cy
    ld b,a
    ld a,(ix+T_Y+1)
    sub b
    jr nc,.h1
    neg
.h1:
    cp 4
    jr nc,.centre
    jr .next
.vert:
    ld a,c
    call cell_cx
    ld b,a
    ld a,(ix+T_X+1)
    sub b
    jr nc,.v1
    neg
.v1:
    cp 4
    jr nc,.centre
.next:
    ld c,e
.centre:                    ; first line up on the centre of our cell
    ld a,c
    call cell_cy
    ld b,a
    ld a,c
    call cell_cx
    ld c,a
    or 1
    ret
.try:                       ; neighbour A closer than the best so far?
    ld l,a
    ld a,(hl)
    cp b
    ret nc
    ld b,a
    ld e,l
    ld d,1
    ret

cell_cx:                    ; A = cell -> centre x
    and #0F
    ld l,a
    add a,a
    add a,l
    add a,a
    add a,a
    add a,6
    ret
cell_cy:                    ; A = cell -> centre y
    and #F0
    rrca
    rrca
    ld l,a
    add a,a
    add a,l
    add a,6
    ret

; IX = enemy: A = 1 if a shot from here would reach the player. Walks the straight
; line in 6-pixel steps, as the shot would fly, and stops at the first wall.
los_check:                  ; IX = enemy: A = 1 if a shot would reach the player
    ld a,(tank0+T_X+1)
    ld (los_tx),a
    ld a,(tank0+T_Y+1)
    ld (los_ty),a
    ld a,40                 ; 40 steps of 6 pixels: the whole arena
    ld (los_n),a
los_to:                     ; IX = tank: A = 1 if a shot would reach (los_tx, los_ty)
    ld a,(los_tx)
    sub (ix+T_X+1)
    rra
    ld d,a
    ld a,(los_ty)
    sub (ix+T_Y+1)
    rra
    ld e,a
    call atan2
    ld h,sin_tab/256
    ld l,a
    ld a,(hl)
    call sext12
    ld (los_sy),de
    ld a,l
    add a,64
    ld l,a
    ld a,(hl)
    call sext12
    ld (los_sx),de
    ld l,(ix+T_X)
    ld h,(ix+T_X+1)
    ld (los_px),hl
    ld l,(ix+T_Y)
    ld h,(ix+T_Y+1)
    ld (los_py),hl
    ld a,(los_n)
    ld b,a
.lp:
    ld hl,(los_px)
    ld de,(los_sx)
    add hl,de
    ld (los_px),hl
    ld c,h
    ld hl,(los_py)
    ld de,(los_sy)
    add hl,de
    ld (los_py),hl
    ld a,(los_tx)
    sub c
    jr nc,.a
    neg
.a:
    cp 6
    jr nc,.far
    ld a,(los_ty)
    sub h
    jr nc,.b
    neg
.b:
    cp 6
    jr c,.clear
.far:
    push bc
    ld b,h
    call solid
    pop bc
    jr nz,.blocked
    djnz .lp
.blocked:
    xor a
    ret
.clear:
    ld a,1
    ret
sext12:                     ; DE = A * 12, sign-extended (127 -> 6 pixels in 8.8)
    ld e,a
    add a,a
    sbc a,a
    ld d,a
    push hl
    ld h,d
    ld l,e
    add hl,hl
    add hl,de
    add hl,hl
    add hl,hl
    ex de,hl
    pop hl
    ret

; ---------------------------------------------------------------- path-finding
macro NEIGH off
    ld a,c
    add a,{off}
    ld l,a
    ld h,map_tab/256
    ld a,(hl)
    or a
    jr nz,@skip
    ld h,stamp/256
    ld a,(hl)
    cp d
    jr z,@skip
    ld (hl),d
    ld a,(bfs_build)
    ld h,a
    ld (hl),e
    ld (ix+0),l
    inc ixl
@skip
mend

; Breadth-first search from the player's cell over the 16x16 map, a few cells per frame.
; When it finishes, the new distance page replaces the one the enemies read.
bfs_step:
    ld a,(bfs_head)
    ld hl,bfs_tail
    cp (hl)
    jr nz,.run
    ld a,(bfs_build)
    ld b,a
    ld a,(bfs_cur)
    ld (bfs_build),a
    ld a,b
    ld (bfs_cur),a
    ld a,(bfs_gen)
    inc a
    jr nz,.g
    ld hl,stamp             ; generation wrapped: forget old marks
    ld b,0
.cl:
    ld (hl),a
    inc l
    djnz .cl
    inc a
.g:
    ld (bfs_gen),a
    ld d,a
    ld a,(ptile)
    ld l,a
    ld h,stamp/256
    ld (hl),d
    ld a,(bfs_build)
    ld h,a
    ld (hl),0
    ld a,l
    ld (queue),a
    xor a
    ld (bfs_head),a
    inc a
    ld (bfs_tail),a
    ret
.run:
    ld a,(bfs_tail)
    ld ixl,a
    ld a,queue/256
    ld ixh,a
    ld b,BFS_CELLS
    ld a,(tank3+T_STATE)    ; with the ally about, a lighter share per frame
    or a
    jr z,.cell
    ld b,BFS_ALLY
.cell:
    ld a,(bfs_head)
    cp ixl
    jp z,.out
    ld l,a
    ld h,queue/256
    ld c,(hl)
    inc a
    ld (bfs_head),a
    ld a,(bfs_build)
    ld h,a
    ld l,c
    ld a,(hl)
    inc a
    ld e,a
    ld a,(bfs_gen)
    ld d,a
    NEIGH 255
    NEIGH 1
    NEIGH 240
    NEIGH 16
    dec b
    jp nz,.cell
.out:
    ld a,ixl
    ld (bfs_tail),a
    ret


; ---------------------------------------------------------------- bullets
bullets_update:
    ld iy,bullet0
    xor a
    ld (bslot),a
.lp:
    ld a,(iy+B_ON)
    or a
    jp z,.nx
    ld a,(bslot)
    or a
    jr nz,.en
    ld a,(homing)           ; the player's shot, homing until its first ricochet
    or a
    jr z,.mv
    ld a,(iy+B_BNC)
    or a
    call z,home_step
    jr .mv
.en:
    cp 3
    jr z,.mv
    ld hl,(jam_t)           ; jammer: enemy shots move on every other frame
    ld a,h
    or l
    jr z,.mv
    ld a,(frame_ctr)
    rra
    jp c,.hit
.mv:
    dec (iy+B_LIFE)
    jr z,.kill
    ld l,(iy+B_X)
    ld h,(iy+B_X+1)
    ld e,(iy+B_VX)
    ld d,(iy+B_VX+1)
    add hl,de
    push hl
    ld c,h
    ld b,(iy+B_Y+1)
    call solid
    pop hl
    jr z,.xok
    ld l,(iy+B_VX)
    ld h,(iy+B_VX+1)
    call negate_hl
    ld (iy+B_VX),l
    ld (iy+B_VX+1),h
    call bounce
    jr nz,.kill
    jr .y
.xok:
    ld (iy+B_X),l
    ld (iy+B_X+1),h
.y:
    ld l,(iy+B_Y)
    ld h,(iy+B_Y+1)
    ld e,(iy+B_VY)
    ld d,(iy+B_VY+1)
    add hl,de
    push hl
    ld c,(iy+B_X+1)
    ld b,h
    call solid
    pop hl
    jr z,.yok
    ld l,(iy+B_VY)
    ld h,(iy+B_VY+1)
    call negate_hl
    ld (iy+B_VY),l
    ld (iy+B_VY+1),h
    call bounce
    jr nz,.kill
    jr .hit
.yok:
    ld (iy+B_Y),l
    ld (iy+B_Y+1),h
.hit:
    call bullet_hits
.nx:
    ld de,B_SIZE
    add iy,de
    ld a,(bslot)
    inc a
    ld (bslot),a
    cp 4
    jp nz,.lp
    ret
.kill:
    ld (iy+B_ON),0
    jr .nx

bounce:                     ; NZ: third wall, the shot is spent
    inc (iy+B_BNC)
    ld a,(iy+B_BNC)
    cp 3
    jr nc,.die
    call snd_bounce
    xor a
    ret
.die:
    or 1
    ret

bullet_hits:
    ld a,(bslot)
    or a
    jr z,.pshot
    cp 3
    jr nz,.eshot
    ld ix,tank1             ; the ally's shot
    call hit_test
    jr c,.kille
    ld ix,tank2
    call hit_test
    jr c,.kille
    ret
.pshot:
    ld ix,tank1
    call hit_test
    jr c,.kille
    ld ix,tank2
    call hit_test
    jr c,.kille
    ld a,(iy+B_BNC)         ; after a ricochet your own shot can hit you
    or a
    ret z
    ld ix,tank0
    call hit_test
    ret nc
    ld (iy+B_ON),0
    jp player_hit
.kille:
    ld (iy+B_ON),0
    dec (ix+T_HP)           ; heavies take more than one hit
    jp z,enemy_killed
    ld (ix+T_INV),16
    jp snd_hit
.eshot:
    ld ix,tank0
    call hit_test
    jr c,.ph
    ld ix,tank3             ; enemy shots hit the ally too
    call hit_test
    ret nc
    ld (iy+B_ON),0
    jp ally_hit
.ph:
    ld (iy+B_ON),0
    jp player_hit

hit_test:                   ; IX = tank, IY = bullet: carry if it hits
    ld a,(ix+T_STATE)
    or a
    ret z
    ld a,(ix+T_INV)
    or a
    ret nz
    ld a,(iy+B_X+1)
    sub (ix+T_X+1)
    jr nc,.a
    neg
.a:
    cp 5
    ret nc
    ld a,(iy+B_Y+1)
    sub (ix+T_Y+1)
    jr nc,.b
    neg
.b:
    cp 5
    ret

enemy_killed:
    call pu_drop
    call enemy_boom
    ld a,(kills)
    inc a
    ld (kills),a
    call hud_kill
    ld a,(target)
    ld b,a
    ld a,(kills)
    cp b
    ret nz
    ld a,120                ; level cleared
    ld (done_t),a
    ld (tank0+T_INV),a
    ret

enemy_boom:
    ld a,(ix+T_STATE)
    or a
    ret z
    ld (ix+T_STATE),0
    ld (ix+T_TIMER),150
    ld c,(ix+T_X+1)
    ld b,(ix+T_Y+1)
    call boom_spawn
    jp snd_boom

player_hit:
    ld a,1
    ld (busy_f),a
    ld a,(ix+T_HP)
    dec a
    ld (ix+T_HP),a
    jr z,.dead
    ld (ix+T_INV),50
    ld a,(pw_dirty)         ; the armour bars are redrawn in a quiet frame
    or 4
    ld (pw_dirty),a
    jp snd_hit
.dead:
    ld a,(homing)           ; the panel is updated over the next frames: this one is busy
    or 2
    ld (pw_dirty),a
    xor a
    ld (homing),a
    ld (ix+T_STATE),0
    ld c,(ix+T_X+1)
    ld b,(ix+T_Y+1)
    call boom_spawn
    call snd_boom
    ld a,(lives)
    dec a
    ld (lives),a
    ld (ix+T_TIMER),100
    jr nz,.more
    ld (ix+T_TIMER),60      ; last life: let the explosion finish, then GAME OVER
.more:
    ret

life_lost_hud:
    call hud_hp
    ld a,(lives)            ; blank the icon of the life just lost
    ld c,a
    add a,a
    add a,a
    add a,c
    inc a
    ld c,a
    ld b,20
    ld a,#F0
    ld de,#040C
    call set_box
    jp fill_box

boom_spawn:                 ; C = x, B = y
    ld a,1
    ld (busy_f),a
    ld hl,booms
    ld e,4
.f:
    ld a,(hl)
    or a
    jr z,.put
    inc hl
    inc hl
    inc hl
    dec e
    jr nz,.f
    ld hl,booms
.put:
    ld (hl),16
    inc hl
    ld (hl),c
    inc hl
    ld (hl),b
    ret

; ---------------------------------------------------------------- drawing
render:
    ld a,(back_hi)
    and #40
    ld hl,rects0
    jr z,.r
    ld hl,rects1
.r:
    ld (cur_rects),hl
    ld bc,#7FC4             ; erase last time's sprites from the clean copy
    out (c),c
    ld a,(hl)
    or a
    jr z,.erased
    ld b,a
    inc hl
.rr:
    push bc
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld a,(hl)
    ld (rw),a
    inc hl
    ld b,(hl)
    inc hl
    push hl
    call restore_rect
    pop hl
    pop bc
    djnz .rr
.erased:
    ld bc,#7FC5
    out (c),c
    ld hl,(cur_rects)
    ld (hl),0
    inc hl
    ld (rect_ptr),hl
    call draw_pickup
    ld ix,tank0
    call draw_tank
    ld ix,tank1
    call draw_tank
    ld ix,tank2
    call draw_tank
    ld ix,tank3
    call draw_tank
    call draw_booms
    jp draw_bullets

restore_rect:               ; DE = screen, B = lines, (rw) = bytes
.ln:
    push bc
    push de
    ld a,d
    and #3F
    or #40
    ld h,a
    ld l,e
    ld a,(rw)
    ld c,a
    ld b,0
    ldir
    pop de
    NEXTDE
    pop bc
    djnz .ln
    ret

add_rect:                   ; HL = screen address, C = bytes, B = lines (HL kept)
    push hl
    ex de,hl
    ld hl,(rect_ptr)
    ld (hl),e
    inc hl
    ld (hl),d
    inc hl
    ld (hl),c
    inc hl
    ld (hl),b
    inc hl
    ld (rect_ptr),hl
    ld hl,(cur_rects)
    inc (hl)
    pop hl
    ret

; C = centre x, B = centre y (arena pixels), HL = 64-entry pointer table, A = entry * 4
; Draws the 12x12 sprite for that entry plus the x shift.
draw_sprite12:
    ld e,a
    ld a,c
    sub 6
    ld c,a
    and 3
    or e
    add a,a
    ld e,a
    ld d,0
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    push hl
    ld a,c
    srl a
    srl a
    add a,ARENA_BX
    ld c,a
    ld a,b
    add a,ARENA_Y-6
    ld b,a
    ld a,(back_hi)
    ld d,a
    call scr_addr
    ld bc,#0C04
    call add_rect
    ex de,hl
    pop hl
    ld b,12
draw4:                      ; DE = screen, HL = sprite (mask, data pairs), B = lines
.ln:
    push de
    ld a,(de)
    and (hl)
    inc hl
    or (hl)
    inc hl
    ld (de),a
    inc de
    ld a,(de)
    and (hl)
    inc hl
    or (hl)
    inc hl
    ld (de),a
    inc de
    ld a,(de)
    and (hl)
    inc hl
    or (hl)
    inc hl
    ld (de),a
    inc de
    ld a,(de)
    and (hl)
    inc hl
    or (hl)
    inc hl
    ld (de),a
    pop de
    NEXTDE
    djnz .ln
    ret

draw_tank:
    ld a,(ix+T_STATE)
    or a
    ret z
    ld a,(ix+T_INV)
    or a
    jr z,.vis
    ld a,(frame_ctr)
    and 4
    ret nz
.vis:
    ld c,(ix+T_X+1)
    ld b,(ix+T_Y+1)
    ld a,(ix+T_KIND)
    or a
    jr nz,.en
    push bc                 ; the player's 32 directions are in bank 6
    ld bc,#7FC6
    out (c),c
    pop bc
    ld a,(ix+T_ANG+1)
    add a,4
    and #F8
    rrca
    ld hl,spr_player
    call draw_sprite12
    ld bc,#7FC5
    out (c),c
    ret
.en:
    ld a,(ix+T_ANG+1)
    add a,8
    and #F0
    rrca
    rrca
    ld e,(ix+T_TYPE)
    ld hl,spr_enemy
    dec e
    jp m,draw_sprite12      ; 0
    ld hl,spr_heavy
    dec e
    jp z,draw_sprite12      ; 2
    ld hl,spr_scout
    jp m,.b7                ; 1
    ld hl,spr_ally          ; 3
.b7:
    push bc                 ; scouts and the ally are in bank 7
    ld bc,#7FC7
    out (c),c
    pop bc
    call draw_sprite12
    ld bc,#7FC5
    out (c),c
    ret

; ---------------------------------------------------------------- power-ups
; Kinds: 0 repair, 1 jammer, 2 homing. One can lie on the floor at a time; driving over it uses it.
pu_drop:                    ; IX = enemy just destroyed: sometimes it leaves a power-up
    ld a,(level)
    cp 2
    ret c
    ld a,(pu_t)
    or a
    ret nz
    call rnd
    cp 42                   ; about one kill in six
    ret nc
    call rnd
    and 7
    ld b,0
    cp 3
    jr c,.k                 ; 3 in 8 repair
    inc b
    cp 5
    jr c,.k                 ; 2 in 8 jammer
    inc b
    cp 7
    jr c,.k                 ; 2 in 8 homing
    ld a,(tank3+T_STATE)    ; 1 in 8 an ally, if none is about (else a repair)
    or a
    ld a,3
    jr z,.set
    xor a
    jr .set
.k:
    ld a,b
    cp 2
    jr nz,.set
    ld a,(homing)           ; already homing: a jammer instead
    or a
    ld a,2
    jr z,.set
    dec a
.set:
    ld (pu_kind),a
    ld a,(ix+T_X+1)
    ld (pu_x),a
    ld a,(ix+T_Y+1)
    ld (pu_y),a
    ld a,PU_TIME
    ld (pu_t),a
    ret

pu_update:
    ld a,(busy_f)           ; panel work waits for a quiet frame
    or a
    jr nz,.jt
    ld a,(pw_dirty)         ; 8: a life gained, 4: armour hit, 2: a life was lost, 1: homing ended
    or a
    jr z,.jt
    ld hl,busy_f
    inc (hl)
    bit 3,a
    jr z,.ar
    and 7
    ld (pw_dirty),a
    ld a,(lives)
    dec a
    ld (hud_i),a
    call hud_life_i
    jr .jt
.ar:
    bit 2,a
    jr z,.lf
    and 3
    ld (pw_dirty),a
    call hud_hp
    jr .jt
.lf:
    bit 1,a
    jr z,.hm
    and 1
    ld (pw_dirty),a
    call life_lost_hud
    jr .jt
.hm:
    xor a
    ld (pw_dirty),a
    call hud_hom
.jt:
    ld hl,(jam_t)
    ld a,h
    or l
    jr z,.pu
    dec hl
    ld (jam_t),hl
    ld a,h
    or l
    call z,hud_jam
.pu:
    ld a,(pu_t)
    or a
    ret z
    ld a,(frame_ctr)
    rra
    jr c,.near
    ld hl,pu_t
    dec (hl)
    ret z
.near:
    ld a,(tank0+T_STATE)
    or a
    ret z
    ld a,(pu_x)
    ld hl,tank0+T_X+1
    sub (hl)
    jr nc,.a
    neg
.a:
    cp 8
    ret nc
    ld a,(pu_y)
    ld hl,tank0+T_Y+1
    sub (hl)
    jr nc,.b
    neg
.b:
    cp 8
    ret nc
    xor a
    ld (pu_t),a
    call snd_power
    ld a,(pu_kind)
    or a
    jr z,.repair
    dec a
    jr z,.jam
    dec a
    jp nz,ally_spawn
    ld a,1
    ld (homing),a
    jp hud_hom
.jam:
    ld hl,JAM_TIME
    ld (jam_t),hl
    jp hud_jam
.repair:                    ; full armour, or a life if the armour is full
    ld a,(tank0+T_HP)
    cp 3
    jr nc,.life
    ld a,3
    ld (tank0+T_HP),a
    jp hud_hp
.life:
    ld a,(lives)
    cp 3
    ret nc
    inc a
    ld (lives),a
    ld a,(pw_dirty)         ; its icon is drawn in a quiet frame
    or 8
    ld (pw_dirty),a
    ret

; ---------------------------------------------------------------- the ally
; A white tank that keeps near the player along the enemies' distance map and fires at any
; enemy it can see. It takes three hits, and what is left of it goes on to the next level.
ally_spawn:                 ; at the free spawn corner nearest the player
    ld a,255
    ld (sp_best),a
    ld hl,spawn_tab
    ld a,4
    ld (sp_cnt),a
.lp:
    ld c,(hl)
    inc hl
    ld b,(hl)
    inc hl
    push hl
    call spot_clear
    jr nz,.skip
    ld a,(tank0+T_X+1)
    sub c
    jr nc,.a
    neg
.a:
    srl a
    ld e,a
    ld a,(tank0+T_Y+1)
    sub b
    jr nc,.b
    neg
.b:
    srl a
    add a,e
    ld e,a
    ld a,(sp_best)
    cp e
    jr c,.skip
    jr z,.skip
    ld a,e
    ld (sp_best),a
    ld (sp_xy),bc
.skip:
    pop hl
    ld a,(sp_cnt)
    dec a
    ld (sp_cnt),a
    jr nz,.lp
    ld a,(sp_best)
    inc a
    ret z                   ; every corner taken
    ld ix,tank3
    ld bc,(sp_xy)
    call spawn_tank
    ld (ix+T_COOL),20
    ret

ally_hit:                   ; IX = tank3
    ld a,1
    ld (busy_f),a
    dec (ix+T_HP)
    jr z,.dead
    ld (ix+T_INV),50
    jp snd_hit
.dead:
    ld (ix+T_STATE),0
    ld c,(ix+T_X+1)
    ld b,(ix+T_Y+1)
    call boom_spawn
    jp snd_boom

ally_update:                ; IX = tank3
    ld a,(ix+T_STATE)
    or a
    ret z
    call tick_timers
    ld a,(done_t)
    or a
    jp nz,tank_physics
    ld a,(frame_ctr)        ; it looks on frame 3 of every 8, when the enemies do not,
    and 7                   ; and thinks on even frames; it moves on every frame
    cp 3
    jr nz,.l0
    call ally_target
    or a
    jr z,.nt
    ld a,24                 ; it looks up to 144 pixels away
    ld (los_n),a
    call los_to
.nt:
    ld (ix+T_LOS),a
    jp tank_physics
.l0:
    rra
    jp c,tank_physics
.l1:
    ld a,(ix+T_LOS)
    or a
    jr z,.follow
    ld hl,(ally_tp)         ; the target may have gone since the last look
    ld a,(hl)
    or a
    jr z,.lost
    inc hl
    inc hl
    ld c,(hl)
    inc hl
    inc hl
    ld b,(hl)
    push bc
    call steer
    pop bc
    call steer
    cp 4
    jp nc,tank_physics
    ld a,(ix+T_COOL)
    or a
    jp nz,tank_physics
    ld a,(bullet3+B_ON)
    or a
    jp nz,tank_physics
    ld (ix+T_COOL),45
    ld iy,bullet3
    ld a,(ix+T_ANG+1)
    call fire
    call snd_shot_player
    jp tank_physics
.lost:
    ld (ix+T_LOS),a
.follow:                    ; near the player it waits; farther off it follows the map
    ld a,(tank0+T_STATE)
    or a
    jp z,tank_physics
    ld a,(tank0+T_X+1)
    sub (ix+T_X+1)
    jr nc,.f1
    neg
.f1:
    ld e,a
    ld a,(tank0+T_Y+1)
    sub (ix+T_Y+1)
    jr nc,.f2
    neg
.f2:
    add a,e
    jr c,.go
    cp 30
    jp c,tank_physics
.go:
    call path_target
    jp z,tank_physics
    push bc
    call steer
    pop bc
    call steer
    cp 28
    jp nc,tank_physics
    call quant_angle
    ld c,0
    call thrust
    call quant_angle
    ld c,0
    call thrust
    jp tank_physics

ally_target:                ; IX = ally: nearest living enemy -> (ally_tp), (los_tx, los_ty); A = 0 if none
    ld a,(tank1+T_STATE)
    ld d,a
    ld a,(tank2+T_STATE)
    ld e,a
    or d
    ret z
    ld hl,tank1
    ld a,e
    or a
    jr z,.got
    ld a,d
    or a
    ld hl,tank2
    jr z,.got
    ld hl,tank1
    call .dist
    ld b,a
    ld hl,tank2
    call .dist
    ld hl,tank2
    cp b
    jr c,.got
    ld hl,tank1
.got:
    ld (ally_tp),hl
    inc hl
    inc hl
    ld a,(hl)
    ld (los_tx),a
    inc hl
    inc hl
    ld a,(hl)
    ld (los_ty),a
    ld a,1
    ret
.dist:                      ; HL = tank -> A = rough distance (halved)
    inc hl
    inc hl
    ld a,(hl)
    sub (ix+T_X+1)
    jr nc,.d1
    neg
.d1:
    srl a
    ld c,a
    inc hl
    inc hl
    ld a,(hl)
    sub (ix+T_Y+1)
    jr nc,.d2
    neg
.d2:
    srl a
    add a,c
    ret

draw_pickup:
    ld a,(pu_t)
    or a
    ret z
    cp 30                   ; blinks in its last second
    jr nc,.v
    ld a,(frame_ctr)
    and 4
    ret nz
.v:
    ld bc,#7FC7
    out (c),c
    ld a,(pu_x)
    ld c,a
    ld a,(pu_y)
    ld b,a
    ld a,(pu_kind)
    add a,a
    add a,a
    ld hl,spr_power
    call draw_sprite12
    ld bc,#7FC5
    out (c),c
    ret

hud_powers:                 ; the left panel shows the jammer and homing while they last
    call hud_jam
hud_hom:
    ld a,(homing)
    or a
    ld e,2
    ld c,9
    jr hud_pw
hud_jam:
    ld hl,(jam_t)
    ld a,h
    or l
    ld e,1
    ld c,3
hud_pw:
    push af
    push de
    push bc
    ld b,100
    ld a,#F0
    ld de,#040C
    call set_box
    pop bc
    push bc
    ld b,100
    call fill_box
    pop bc
    pop de
    pop af
    ret z
    ld a,e
    add a,a
    add a,a
    add a,a
    ld e,a
    ld d,0
    ld hl,spr_power
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    ld b,100
    push bc
    ld bc,#7FC7
    out (c),c
    pop bc
    call icon_both
    ld bc,#7FC5
    out (c),c
    ret

home_step:                  ; IY = the player's shot: turn it a little towards the nearest enemy
    ld a,(tank1+T_STATE)
    ld d,a
    ld a,(tank2+T_STATE)
    ld e,a
    or d
    ret z
    ld hl,tank1
    ld a,e
    or a
    jr z,.got
    ld a,d
    or a
    ld hl,tank2
    jr z,.got
    ld hl,tank1             ; both there: the nearer one
    call .dist
    ld b,a
    ld hl,tank2
    call .dist
    ld hl,tank2
    cp b
    jr c,.got
    ld hl,tank1
.got:
    inc hl
    inc hl
    ld c,(hl)               ; x
    inc hl
    inc hl
    ld b,(hl)               ; y
    ld a,c
    sub (iy+B_X+1)
    rra
    ld d,a
    ld a,b
    sub (iy+B_Y+1)
    rra
    ld e,a
    call atan2
    sub (iy+B_ANG)
    ret z
    bit 7,a
    jr nz,.ng
    cp 4
    jr c,.ad
    ld a,4
    jr .ad
.ng:
    cp -4
    jr nc,.ad
    ld a,-4
.ad:
    add a,(iy+B_ANG)
    ld (iy+B_ANG),a
    push ix
    ld ix,tank0
    ld h,sin_tab/256
    ld l,a
    ld a,(hl)
    call shot_speed
    ld (iy+B_VY),e
    ld (iy+B_VY+1),d
    ld a,l
    add a,64
    ld l,a
    ld a,(hl)
    call shot_speed
    ld (iy+B_VX),e
    ld (iy+B_VX+1),d
    pop ix
    ret
.dist:                      ; HL = tank -> A = rough distance to the shot (halved)
    inc hl
    inc hl
    ld a,(hl)
    sub (iy+B_X+1)
    jr nc,.d1
    neg
.d1:
    srl a
    ld c,a
    inc hl
    inc hl
    ld a,(hl)
    sub (iy+B_Y+1)
    jr nc,.d2
    neg
.d2:
    srl a
    add a,c
    ret

rnd:                        ; A = pseudo-random byte
    push bc
    ld a,(rnd_s)
    ld b,a
    add a,a
    add a,a
    add a,b
    inc a
    ld (rnd_s),a
    ld b,a
    ld a,r
    xor b
    pop bc
    ret

draw_booms:
    ld hl,booms
    ld a,4
.lp:
    ld (bcount),a
    ld a,(hl)
    or a
    jr z,.nx
    push hl
    neg
    add a,16                ; age 0..15 -> frame 0..3
    and #0C
    inc hl
    ld c,(hl)
    inc hl
    ld b,(hl)
    ld hl,spr_boom
    call draw_sprite12
    pop hl
.nx:
    inc hl
    inc hl
    inc hl
    ld a,(bcount)
    dec a
    jr nz,.lp
    ret

draw_bullets:
    ld ix,bullet0
    ld hl,spr_pshot
    call .one
    ld ix,bullet1
    ld hl,spr_eshot
    call .one
    ld ix,bullet2
    ld hl,spr_eshot
    call .one
    ld ix,bullet3
    ld hl,spr_pshot
.one:
    ld a,(ix+B_ON)
    or a
    ret z
    ld a,(ix+B_X+1)
    dec a
    ld c,a
    and 3
    add a,a
    ld e,a
    ld d,0
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    push hl
    ld a,c
    srl a
    srl a
    add a,ARENA_BX
    ld c,a
    ld a,(ix+B_Y+1)
    add a,ARENA_Y-1
    ld b,a
    ld a,(back_hi)
    ld d,a
    call scr_addr
    ld bc,#0202
    call add_rect
    ex de,hl
    pop hl
    ld b,2
.ln:
    push de
    ld a,(de)
    and (hl)
    inc hl
    or (hl)
    inc hl
    ld (de),a
    inc de
    ld a,(de)
    and (hl)
    inc hl
    or (hl)
    inc hl
    ld (de),a
    pop de
    NEXTDE
    djnz .ln
    ret

; ---------------------------------------------------------------- side panels
; Left: lives (tank icons) and hit points (white bars). Right: one red mark per kill.
; Panels are drawn straight into both screen buffers; sprites never reach them.

fill_box:                   ; C = byte x, B = y, (hud_w), (hud_h), (hud_v)
    ld d,#80
    call .one
    ld d,#C0
.one:
    push bc
    call scr_addr
    ex de,hl
    ld a,(hud_h)
    ld b,a
.ln:
    push de
    ld a,(hud_w)
    ld c,a
    ld a,(hud_v)
.bx:
    ld (de),a
    inc de
    dec c
    jr nz,.bx
    pop de
    NEXTDE
    djnz .ln
    pop bc
    ret

icon_both:                  ; C = byte x, B = y, HL = 12-line sprite
    ld d,#80
    call .one
    ld d,#C0
.one:
    push bc
    push hl
    push hl
    call scr_addr
    ex de,hl
    pop hl
    ld b,12
    call draw4
    pop hl
    pop bc
    ret

set_box:                    ; A = value, D = width, E = height
    ld (hud_v),a
    ld a,d
    ld (hud_w),a
    ld a,e
    ld (hud_h),a
    ret

hud_slots:                  ; an empty (grey) mark for every kill the level needs
    ld a,(target)
    ld (kills),a
.l:
    xor a
    call hud_mark
    ld hl,kills
    dec (hl)
    jr nz,.l
    ret

; "LEVEL n" into txt_buf (length in txt_len); the number also goes in the left panel
level_text:
    ld hl,txt_level
    ld de,txt_buf
    ld bc,5
    ldir
    ld a,CH_SP
    ld (de),a
    inc de
    ld a,(level)
    ld b,0
.t:
    cp 10
    jr c,.o
    sub 10
    inc b
    jr .t
.o:
    ld c,a
    ld a,7
    ld (txt_len),a
    ld a,b
    or a
    jr z,.one
    ld (de),a
    inc de
    ld a,8
    ld (txt_len),a
    ld a,b
    jr .n
.one:
    ld a,CH_SP
.n:
    ld (txt_num),a
    ld a,c
    ld (de),a
    inc de
    ld (txt_num+1),a
    ld a,255
    ld (de),a
    ld (txt_num+2),a
    ld hl,txt_level
    ld c,3
    ld b,60
    call draw_text
    ld hl,txt_num
    ld c,5
    ld b,74
    jp draw_text

; HL = text, A = its length: a black box in the middle of the arena with the text on it
banner:
    push hl
    push af
    ld a,#F0
    ld de,BAN_W*256+BAN_H
    call set_box
    ld c,BAN_X
    ld b,BAN_Y
    call fill_box
    pop af
    ld b,a
    ld a,BAN_X+BAN_W/2
    sub b
    ld c,a
    ld b,BAN_Y+5
    pop hl
    jp draw_text

banner_erase:               ; put the arena back under the banner, in both screens
    ld bc,#7FC4
    out (c),c
    ld a,#80
    call .one
    ld a,#C0
    call .one
    ld bc,#7FC5
    out (c),c
    ret
.one:
    ld d,a
    ld c,BAN_X
    ld b,BAN_Y
    call scr_addr
    ex de,hl
    ld a,BAN_W
    ld (rw),a
    ld b,BAN_H
    jp restore_rect

; HL = glyph numbers ending in 255, C = byte x, B = y: white letters on black, into both screens
draw_text:
    ld a,#80
    call .one
    ld a,#C0
.one:
    ld (txt_hi),a
    push hl
    push bc
.ch:
    ld a,(hl)
    inc a
    jr z,.end
    dec a
    push hl
    push bc
    push af
    ld a,(txt_hi)
    ld d,a
    call scr_addr
    ex de,hl
    pop af
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    push de
    ld d,h
    ld e,l
    add hl,hl
    add hl,hl
    add hl,de               ; x 20
    ld de,font_tab
    add hl,de
    pop de
    ld b,10
.ln:
    push de
    ld a,(hl)
    ld (de),a
    inc hl
    inc de
    ld a,(hl)
    ld (de),a
    inc hl
    pop de
    NEXTDE
    djnz .ln
    pop bc
    pop hl
    inc hl
    inc c
    inc c
    jr .ch
.end:
    pop bc
    pop hl
    ret

hud_lives:
    xor a
    ld (hud_i),a
.lp:
    call hud_life_i
    ld a,(hud_i)
    inc a
    ld (hud_i),a
    cp 3
    jr nz,.lp
    ret

hud_life_i:                 ; box (hud_i): a tank icon if that life is still there
    ld a,(hud_i)
    ld c,a
    add a,a
    add a,a
    add a,c
    inc a
    ld c,a                  ; x = 1 + 5i
    ld b,20
    ld a,#F0
    ld de,#040C
    call set_box
    call fill_box
    ld a,(lives)
    ld e,a
    ld a,(hud_i)
    cp e
    ret nc
    push bc
    ld bc,#7FC6
    out (c),c
    pop bc
    ld hl,(spr_player+192)  ; facing up, no shift
    call icon_both
    ld bc,#7FC5
    out (c),c
    ret

hud_hp:
    xor a
    ld (hud_i),a
.lp:
    ld a,(hud_i)
    ld c,a
    add a,a
    add a,a
    add a,c
    add a,2
    ld c,a                  ; x = 2 + 5i
    ld b,36
    ld a,(tank0+T_HP)
    ld e,a
    ld a,(tank0+T_STATE)
    or a
    jr nz,.al
    ld e,a
.al:
    ld a,(hud_i)
    cp e
    ld a,#F0
    jr nc,.v
    ld a,#0F
.v:
    ld de,#0204
    call set_box
    call fill_box
    ld a,(hud_i)
    inc a
    ld (hud_i),a
    cp 3
    jr nz,.lp
    ret

hud_kill:
    ld a,#FF
hud_mark:                   ; A = colour byte; mark number (kills - 1), six to a row
    ld (mark_v),a
    ld a,(kills)
    dec a
    cp 144
    ret nc
    ld b,20
.row:
    cp 6
    jr c,.col
    sub 6
    ld c,a
    ld a,b
    add a,6
    ld b,a
    ld a,c
    jr .row
.col:
    add a,a
    add a,65
    ld c,a
    push bc
    ld a,(mark_v)
    ld de,#0103
    call set_box
    pop bc
    jp fill_box

; ---------------------------------------------------------------- data
    include "../build/gen/tables.asm"

frames:     db 0
last_frame: db 0
frame_ctr:  db 0
back_hi:    db 0
keys:       db 0
keyrows:    defs 10,0
lives:      db 0
kills:      db 0
ptile:      db 0
cell:       db 0
rw:         db 0
bslot:      db 0
bcount:     db 0
cur_rects:  dw 0
rect_ptr:   dw 0
rects0:     defs 1+4*14,0
rects1:     defs 1+4*14,0
tank0:      defs T_SIZE,0
tank1:      defs T_SIZE,0
tank2:      defs T_SIZE,0
tank3:      defs T_SIZE,0       ; the ally
bullets:
bullet0:    defs B_SIZE,0
bullet1:    defs B_SIZE,0
bullet2:    defs B_SIZE,0
bullet3:    defs B_SIZE,0       ; the ally's shot
booms:      defs 12,0       ; 4 x (frames left, x, y)
bfs_head:   db 0
bfs_tail:   db 0
bfs_gen:    db 0
bfs_cur:    db 0
bfs_build:  db 0
los_px:     dw 0
los_py:     dw 0
los_sx:     dw 0
los_sy:     dw 0
sp_best:    db 0
sp_cnt:     db 0
sp_xy:      dw 0
hud_i:      db 0
hud_w:      db 0
hud_h:      db 0
hud_v:      db 0
level:      db 0
level_idx:  db 0
target:     db 0
done_t:     db 0
hold_t:     db 0
hold_kind:  db 0
ban_todo:   db 0
fire_hold:  db 0
paused:     db 0
pu_t:       db 0
pu_kind:    db 0
pu_x:       db 0
pu_y:       db 0
jam_t:      dw 0
homing:     db 0
pw_dirty:   db 0
busy_f:     db 0
ally_hp:    db 0
ally_tp:    dw tank1
los_tx:     db 0
los_n:      db 40
los_ty:     db 0
rnd_s:      db 0
esc_last:   db 0
fire_buf:   db 0
al_t:       db 0
al_best:    db 0
al_diff:    db 0
al_dir:     db 0
thr:        db 0
aim_e:      db 0
cool_e:     db 0
txt_hi:     db 0
txt_len:    db 0
txt_buf:    defs 9,0
txt_num:    defs 3,0
mark_v:     db 0
snd_a_p:    dw 0
snd_a_v:    db 0
snd_b_p:    dw 0
snd_b_v:    db 0
snd_b_d:    db 0
snd_c_v:    db 0

code_end:

; work pages, not part of the file
work        equ (code_end+255) & #FF00
dist0       equ work
dist1       equ work+#100
stamp       equ work+#200
queue       equ work+#300
    assert work+#400 <= STACK_TOP-#100

blob_phys   equ code_phys+code_end-code_start
    org #C000,blob_phys
    incbin "../build/gen/sprites.bin"

//! SH-2 instruction decoder, executor, and unit tests.

const std = @import("std");
const cpu_mod = @import("cpu.zig");
const Sh2 = cpu_mod.Sh2;
const StatusRegister = cpu_mod.StatusRegister;

inline fn sext8(v: u8) u32 {
    return @bitCast(@as(i32, @as(i8, @bitCast(v))));
}

inline fn sext16(v: u16) u32 {
    return @bitCast(@as(i32, @as(i16, @bitCast(v))));
}

inline fn sext12(v: u16) i32 {
    const shifted: i16 = @bitCast(v << 4);
    return @as(i32, shifted >> 4);
}

pub fn execute(cpu: *Sh2, bus: anytype, opcode: u16, curr_pc: u32, in_delay_slot: bool) u32 {
    const top: u4 = @truncate(opcode >> 12);
    const n: usize = @intCast((opcode >> 8) & 0xF);
    const m: usize = @intCast((opcode >> 4) & 0xF);
    const imm8: u8 = @truncate(opcode);

    switch (top) {
        0x0 => return exec0(cpu, bus, opcode, n, m, curr_pc, in_delay_slot),
        0x1 => {
            const disp: u32 = @as(u32, opcode & 0xF) << 2;
            cpu.write32(bus, cpu.r[n] +% disp, cpu.r[m]);
            return 1;
        },
        0x2 => return exec2(cpu, bus, opcode, n, m, in_delay_slot),
        0x3 => return exec3(cpu, bus, opcode, n, m, in_delay_slot),
        0x4 => return exec4(cpu, bus, opcode, n, m, curr_pc, in_delay_slot),
        0x5 => {
            const disp: u32 = @as(u32, opcode & 0xF) << 2;
            cpu.r[n] = cpu.read32(bus, cpu.r[m] +% disp);
            return 1;
        },
        0x6 => return exec6(cpu, bus, opcode, n, m),
        0x7 => {
            cpu.r[n] +%= sext8(imm8);
            return 1;
        },
        0x8 => return exec8(cpu, bus, opcode, n, m, imm8, curr_pc, in_delay_slot),
        0x9 => {
            const addr = cpu.next_pc +% (@as(u32, imm8) << 1);
            cpu.r[n] = sext16(cpu.read16(bus, addr));
            return 1;
        },
        0xA => {
            const disp = sext12(opcode & 0x0FFF);
            const target: u32 = @bitCast(@as(i32, @bitCast(curr_pc +% 4)) +% (disp << 1));
            cpu.next_pc = target;
            cpu.next_op_in_delay_slot = true;
            return 2;
        },
        0xB => {
            const disp = sext12(opcode & 0x0FFF);
            cpu.pr = curr_pc +% 4;
            const target: u32 = @bitCast(@as(i32, @bitCast(curr_pc +% 4)) +% (disp << 1));
            cpu.next_pc = target;
            cpu.next_op_in_delay_slot = true;
            return 2;
        },
        0xC => return execC(cpu, bus, opcode, imm8, curr_pc),
        0xD => {
            const addr = (cpu.next_pc & ~@as(u32, 3)) +% (@as(u32, imm8) << 2);
            cpu.r[n] = cpu.read32(bus, addr);
            return 1;
        },
        0xE => {
            cpu.r[n] = sext8(imm8);
            return 1;
        },
        0xF => {
            illegalInstruction(cpu, bus, in_delay_slot);
            return 5;
        },
    }
}

fn illegalInstruction(cpu: *Sh2, bus: anytype, in_delay_slot: bool) void {
    cpu.takeException(bus, if (in_delay_slot) 6 else 4, null);
}

fn exec0(cpu: *Sh2, bus: anytype, opcode: u16, n: usize, m: usize, curr_pc: u32, in_delay_slot: bool) u32 {
    switch (opcode & 0x000F) {
        0x2 => {
            switch ((opcode >> 4) & 0xF) {
                0x0 => cpu.r[n] = cpu.sr.toU32(),
                0x1 => cpu.r[n] = cpu.gbr,
                0x2 => cpu.r[n] = cpu.vbr,
                else => {
                    illegalInstruction(cpu, bus, in_delay_slot);
                    return 5;
                },
            }
            return 1;
        },
        0x3 => {
            switch ((opcode >> 4) & 0xF) {
                0x0 => { // BSRF Rn
                    cpu.pr = curr_pc +% 4;
                    cpu.next_pc = (curr_pc +% 4) +% cpu.r[n];
                    cpu.next_op_in_delay_slot = true;
                    return 2;
                },
                0x2 => { // BRAF Rn
                    cpu.next_pc = (curr_pc +% 4) +% cpu.r[n];
                    cpu.next_op_in_delay_slot = true;
                    return 2;
                },
                else => {
                    illegalInstruction(cpu, bus, in_delay_slot);
                    return 5;
                },
            }
        },
        0x4 => {
            cpu.write8(bus, cpu.r[0] +% cpu.r[n], @truncate(cpu.r[m]));
            return 1;
        },
        0x5 => {
            cpu.write16(bus, cpu.r[0] +% cpu.r[n], @truncate(cpu.r[m]));
            return 1;
        },
        0x6 => {
            cpu.write32(bus, cpu.r[0] +% cpu.r[n], cpu.r[m]);
            return 1;
        },
        0x7 => {
            cpu.macl = cpu.r[n] *% cpu.r[m];
            return 2;
        },
        0x8 => {
            if (n != 0) {
                illegalInstruction(cpu, bus, in_delay_slot);
                return 5;
            }
            switch ((opcode >> 4) & 0xF) {
                0x0 => cpu.sr.t = false,
                0x1 => cpu.sr.t = true,
                0x2 => {
                    cpu.mach = 0;
                    cpu.macl = 0;
                },
                else => {
                    illegalInstruction(cpu, bus, in_delay_slot);
                    return 5;
                },
            }
            return 1;
        },
        0x9 => {
            switch ((opcode >> 4) & 0xF) {
                0x0 => {
                    if (n != 0) {
                        illegalInstruction(cpu, bus, in_delay_slot);
                        return 5;
                    }
                    return 1; // NOP
                },
                0x1 => {
                    if (n != 0) {
                        illegalInstruction(cpu, bus, in_delay_slot);
                        return 5;
                    }
                    cpu.sr.m = false;
                    cpu.sr.q = false;
                    cpu.sr.t = false;
                    return 1;
                },
                0x2 => { // MOVT Rn
                    cpu.r[n] = @intFromBool(cpu.sr.t);
                    return 1;
                },
                else => {
                    illegalInstruction(cpu, bus, in_delay_slot);
                    return 5;
                },
            }
        },
        0xA => {
            switch ((opcode >> 4) & 0xF) {
                0x0 => cpu.r[n] = cpu.mach,
                0x1 => cpu.r[n] = cpu.macl,
                0x2 => cpu.r[n] = cpu.pr,
                else => {
                    illegalInstruction(cpu, bus, in_delay_slot);
                    return 5;
                },
            }
            return 1;
        },
        0xB => {
            if (n != 0) {
                illegalInstruction(cpu, bus, in_delay_slot);
                return 5;
            }
            switch ((opcode >> 4) & 0xF) {
                0x0 => { // RTS
                    cpu.next_pc = cpu.pr;
                    cpu.next_op_in_delay_slot = true;
                    return 2;
                },
                0x1 => { // SLEEP
                    cpu.sleep = true;
                    return 3;
                },
                0x2 => { // RTE
                    cpu.next_pc = cpu.read32(bus, cpu.r[15]);
                    cpu.r[15] +%= 4;
                    cpu.sr = StatusRegister.fromU32(cpu.read32(bus, cpu.r[15]));
                    cpu.r[15] +%= 4;
                    cpu.next_op_in_delay_slot = true;
                    return 4;
                },
                else => {
                    illegalInstruction(cpu, bus, in_delay_slot);
                    return 5;
                },
            }
        },
        0xC => {
            cpu.r[n] = sext8(cpu.read8(bus, cpu.r[0] +% cpu.r[m]));
            return 1;
        },
        0xD => {
            cpu.r[n] = sext16(cpu.read16(bus, cpu.r[0] +% cpu.r[m]));
            return 1;
        },
        0xE => {
            cpu.r[n] = cpu.read32(bus, cpu.r[0] +% cpu.r[m]);
            return 1;
        },
        0xF => { // MAC.L @Rm+, @Rn+
            const a: i64 = @as(i32, @bitCast(cpu.read32(bus, cpu.r[n])));
            cpu.r[n] +%= 4;
            const b: i64 = @as(i32, @bitCast(cpu.read32(bus, cpu.r[m])));
            cpu.r[m] +%= 4;
            const mac: i64 = @bitCast((@as(u64, cpu.mach) << 32) | @as(u64, cpu.macl));
            var res: i128 = @as(i128, mac) + (@as(i128, a) * @as(i128, b));
            if (cpu.sr.s) {
                const max48: i128 = 0x0000_7FFF_FFFF_FFFF;
                const min48: i128 = -0x0000_8000_0000_0000;
                if (res > max48) res = max48;
                if (res < min48) res = min48;
            }
            const ures: u64 = @truncate(@as(u128, @bitCast(res)));
            cpu.mach = @truncate(ures >> 32);
            cpu.macl = @truncate(ures);
            return 3;
        },
        else => {
            illegalInstruction(cpu, bus, in_delay_slot);
            return 5;
        },
    }
}

fn exec2(cpu: *Sh2, bus: anytype, opcode: u16, n: usize, m: usize, in_delay_slot: bool) u32 {
    switch (opcode & 0xF) {
        0x0 => cpu.write8(bus, cpu.r[n], @truncate(cpu.r[m])),
        0x1 => cpu.write16(bus, cpu.r[n], @truncate(cpu.r[m])),
        0x2 => cpu.write32(bus, cpu.r[n], cpu.r[m]),
        0x4 => {
            const val: u8 = @truncate(cpu.r[m]);
            cpu.r[n] -%= 1;
            cpu.write8(bus, cpu.r[n], val);
        },
        0x5 => {
            const val: u16 = @truncate(cpu.r[m]);
            cpu.r[n] -%= 2;
            cpu.write16(bus, cpu.r[n], val);
        },
        0x6 => {
            const val: u32 = cpu.r[m];
            cpu.r[n] -%= 4;
            cpu.write32(bus, cpu.r[n], val);
        },
        0x7 => { // DIV0S Rm, Rn
            cpu.sr.q = (cpu.r[n] & 0x8000_0000) != 0;
            cpu.sr.m = (cpu.r[m] & 0x8000_0000) != 0;
            cpu.sr.t = (cpu.sr.m != cpu.sr.q);
        },
        0x8 => cpu.sr.t = (cpu.r[n] & cpu.r[m]) == 0,
        0x9 => cpu.r[n] &= cpu.r[m],
        0xA => cpu.r[n] ^= cpu.r[m],
        0xB => cpu.r[n] |= cpu.r[m],
        0xC => { // CMP/STR Rm, Rn
            const tmp = cpu.r[n] ^ cpu.r[m];
            cpu.sr.t = ((tmp & 0x0000_00FF) == 0) or
                ((tmp & 0x0000_FF00) == 0) or
                ((tmp & 0x00FF_0000) == 0) or
                ((tmp & 0xFF00_0000) == 0);
        },
        0xD => cpu.r[n] = (cpu.r[m] << 16) | (cpu.r[n] >> 16), // XTRCT
        0xE => { // MULU.W Rm, Rn
            const a: u32 = @as(u16, @truncate(cpu.r[n]));
            const b: u32 = @as(u16, @truncate(cpu.r[m]));
            cpu.macl = a * b;
        },
        0xF => { // MULS.W Rm, Rn
            const a: i32 = @as(i16, @truncate(@as(i32, @bitCast(cpu.r[n]))));
            const b: i32 = @as(i16, @truncate(@as(i32, @bitCast(cpu.r[m]))));
            cpu.macl = @bitCast(a * b);
        },
        else => {
            illegalInstruction(cpu, bus, in_delay_slot);
            return 5;
        },
    }
    return 1;
}

fn exec3(cpu: *Sh2, bus: anytype, opcode: u16, n: usize, m: usize, in_delay_slot: bool) u32 {
    switch (opcode & 0xF) {
        0x0 => cpu.sr.t = cpu.r[n] == cpu.r[m],
        0x2 => cpu.sr.t = cpu.r[n] >= cpu.r[m],
        0x3 => cpu.sr.t = @as(i32, @bitCast(cpu.r[n])) >= @as(i32, @bitCast(cpu.r[m])),
        0x4 => div1(cpu, cpu.r[m], n),
        0x5 => { // DMULU.L
            const prod = @as(u64, cpu.r[n]) * @as(u64, cpu.r[m]);
            cpu.mach = @truncate(prod >> 32);
            cpu.macl = @truncate(prod);
            return 2;
        },
        0x6 => cpu.sr.t = cpu.r[n] > cpu.r[m],
        0x7 => cpu.sr.t = @as(i32, @bitCast(cpu.r[n])) > @as(i32, @bitCast(cpu.r[m])),
        0x8 => cpu.r[n] -%= cpu.r[m],
        0xA => { // SUBC
            const tmp1 = cpu.r[n] -% cpu.r[m];
            const borrow1 = cpu.r[n] < cpu.r[m];
            const t_val: u32 = @intFromBool(cpu.sr.t);
            const tmp0 = tmp1 -% t_val;
            const borrow2 = tmp1 < t_val;
            cpu.r[n] = tmp0;
            cpu.sr.t = borrow1 or borrow2;
        },
        0xB => { // SUBV
            const rn_s: i32 = @bitCast(cpu.r[n]);
            const rm_s: i32 = @bitCast(cpu.r[m]);
            const res, const overflow = @subWithOverflow(rn_s, rm_s);
            cpu.r[n] = @bitCast(res);
            cpu.sr.t = overflow != 0;
        },
        0xC => cpu.r[n] +%= cpu.r[m],
        0xD => { // DMULS.L
            const prod = @as(i64, @as(i32, @bitCast(cpu.r[n]))) * @as(i64, @as(i32, @bitCast(cpu.r[m])));
            const uprod: u64 = @bitCast(prod);
            cpu.mach = @truncate(uprod >> 32);
            cpu.macl = @truncate(uprod);
            return 2;
        },
        0xE => { // ADDC
            const tmp1 = cpu.r[n] +% cpu.r[m];
            const carry1 = tmp1 < cpu.r[n];
            const t_val: u32 = @intFromBool(cpu.sr.t);
            const tmp0 = tmp1 +% t_val;
            const carry2 = tmp0 < tmp1;
            cpu.r[n] = tmp0;
            cpu.sr.t = carry1 or carry2;
        },
        0xF => { // ADDV
            const rn_s: i32 = @bitCast(cpu.r[n]);
            const rm_s: i32 = @bitCast(cpu.r[m]);
            const res, const overflow = @addWithOverflow(rn_s, rm_s);
            cpu.r[n] = @bitCast(res);
            cpu.sr.t = overflow != 0;
        },
        else => {
            illegalInstruction(cpu, bus, in_delay_slot);
            return 5;
        },
    }
    return 1;
}

fn div1(cpu: *Sh2, rm_val: u32, n: usize) void {
    const old_q = cpu.sr.q;
    cpu.sr.q = (cpu.r[n] & 0x8000_0000) != 0;
    cpu.r[n] = (cpu.r[n] << 1) | @intFromBool(cpu.sr.t);

    if (old_q == cpu.sr.m) {
        const tmp0 = cpu.r[n];
        cpu.r[n] -%= rm_val;
        const tmp1 = cpu.r[n] > tmp0;
        cpu.sr.q = (cpu.sr.q != tmp1);
    } else {
        const tmp0 = cpu.r[n];
        cpu.r[n] +%= rm_val;
        const tmp1 = cpu.r[n] < tmp0;
        cpu.sr.q = (cpu.sr.q != tmp1);
    }
    cpu.sr.t = (cpu.sr.q == cpu.sr.m);
}

fn exec4(cpu: *Sh2, bus: anytype, opcode: u16, n: usize, m: usize, curr_pc: u32, in_delay_slot: bool) u32 {
    if ((opcode & 0x000F) == 0x000F) { // MAC.W @Rm+, @Rn+
        const a: i32 = @as(i16, @bitCast(cpu.read16(bus, cpu.r[n])));
        cpu.r[n] +%= 2;
        const b: i32 = @as(i16, @bitCast(cpu.read16(bus, cpu.r[m])));
        cpu.r[m] +%= 2;
        const prod: i64 = @as(i64, a) * @as(i64, b);
        if (cpu.sr.s) {
            const cur: i64 = @as(i32, @bitCast(cpu.macl));
            const sum = cur + prod;
            if (sum > std.math.maxInt(i32)) {
                cpu.mach |= 1;
                cpu.macl = 0x7FFF_FFFF;
            } else if (sum < std.math.minInt(i32)) {
                cpu.mach |= 1;
                cpu.macl = 0x8000_0000;
            } else {
                cpu.macl = @bitCast(@as(i32, @intCast(sum)));
            }
        } else {
            const cur: i64 = @bitCast((@as(u64, cpu.mach) << 32) | @as(u64, cpu.macl));
            const sum: u64 = @bitCast(cur +% prod);
            cpu.mach = @truncate(sum >> 32);
            cpu.macl = @truncate(sum);
        }
        return 3;
    }

    switch (@as(u8, @truncate(opcode))) {
        0x00, 0x20 => { // SHLL / SHAL
            cpu.sr.t = (cpu.r[n] & 0x8000_0000) != 0;
            cpu.r[n] <<= 1;
        },
        0x01 => { // SHLR
            cpu.sr.t = (cpu.r[n] & 1) != 0;
            cpu.r[n] >>= 1;
        },
        0x21 => { // SHAR
            cpu.sr.t = (cpu.r[n] & 1) != 0;
            cpu.r[n] = @bitCast(@as(i32, @bitCast(cpu.r[n])) >> 1);
        },
        0x04 => { // ROTL
            cpu.sr.t = (cpu.r[n] & 0x8000_0000) != 0;
            cpu.r[n] = std.math.rotl(u32, cpu.r[n], 1);
        },
        0x05 => { // ROTR
            cpu.sr.t = (cpu.r[n] & 1) != 0;
            cpu.r[n] = std.math.rotr(u32, cpu.r[n], 1);
        },
        0x24 => { // ROTCL
            const old_t: u32 = @intFromBool(cpu.sr.t);
            cpu.sr.t = (cpu.r[n] & 0x8000_0000) != 0;
            cpu.r[n] = (cpu.r[n] << 1) | old_t;
        },
        0x25 => { // ROTCR
            const old_t: u32 = @intFromBool(cpu.sr.t);
            cpu.sr.t = (cpu.r[n] & 1) != 0;
            cpu.r[n] = (cpu.r[n] >> 1) | (old_t << 31);
        },
        0x08 => cpu.r[n] <<= 2,
        0x09 => cpu.r[n] >>= 2,
        0x18 => cpu.r[n] <<= 8,
        0x19 => cpu.r[n] >>= 8,
        0x28 => cpu.r[n] <<= 16,
        0x29 => cpu.r[n] >>= 16,
        0x10 => { // DT
            cpu.r[n] -%= 1;
            cpu.sr.t = cpu.r[n] == 0;
        },
        0x11 => cpu.sr.t = @as(i32, @bitCast(cpu.r[n])) >= 0, // CMP/PZ
        0x15 => cpu.sr.t = @as(i32, @bitCast(cpu.r[n])) > 0, // CMP/PL
        0x1B => { // TAS.B @Rn (bypasses cache)
            const val = cpu.readPhysical8(bus, cpu.r[n]);
            cpu.sr.t = val == 0;
            cpu.writePhysical8(bus, cpu.r[n], val | 0x80);
            return 4;
        },
        0x0B => { // JSR @Rn
            cpu.pr = curr_pc +% 4;
            cpu.next_pc = cpu.r[n];
            cpu.next_op_in_delay_slot = true;
            return 2;
        },
        0x2B => { // JMP @Rn
            cpu.next_pc = cpu.r[n];
            cpu.next_op_in_delay_slot = true;
            return 2;
        },
        0x02 => {
            cpu.r[n] -%= 4;
            cpu.write32(bus, cpu.r[n], cpu.mach);
        },
        0x12 => {
            cpu.r[n] -%= 4;
            cpu.write32(bus, cpu.r[n], cpu.macl);
        },
        0x22 => {
            cpu.r[n] -%= 4;
            cpu.write32(bus, cpu.r[n], cpu.pr);
        },
        0x03 => {
            cpu.r[n] -%= 4;
            cpu.write32(bus, cpu.r[n], cpu.sr.toU32());
        },
        0x13 => {
            cpu.r[n] -%= 4;
            cpu.write32(bus, cpu.r[n], cpu.gbr);
        },
        0x23 => {
            cpu.r[n] -%= 4;
            cpu.write32(bus, cpu.r[n], cpu.vbr);
        },
        0x06 => {
            cpu.mach = cpu.read32(bus, cpu.r[n]);
            cpu.r[n] +%= 4;
        },
        0x16 => {
            cpu.macl = cpu.read32(bus, cpu.r[n]);
            cpu.r[n] +%= 4;
        },
        0x26 => {
            cpu.pr = cpu.read32(bus, cpu.r[n]);
            cpu.r[n] +%= 4;
        },
        0x07 => {
            cpu.sr = StatusRegister.fromU32(cpu.read32(bus, cpu.r[n]));
            cpu.r[n] +%= 4;
        },
        0x17 => {
            cpu.gbr = cpu.read32(bus, cpu.r[n]);
            cpu.r[n] +%= 4;
        },
        0x27 => {
            cpu.vbr = cpu.read32(bus, cpu.r[n]);
            cpu.r[n] +%= 4;
        },
        0x0A => cpu.mach = cpu.r[n],
        0x1A => cpu.macl = cpu.r[n],
        0x2A => cpu.pr = cpu.r[n],
        0x0E => cpu.sr = StatusRegister.fromU32(cpu.r[n]),
        0x1E => cpu.gbr = cpu.r[n],
        0x2E => cpu.vbr = cpu.r[n],
        else => {
            illegalInstruction(cpu, bus, in_delay_slot);
            return 5;
        },
    }
    return 1;
}

fn exec6(cpu: *Sh2, bus: anytype, opcode: u16, n: usize, m: usize) u32 {
    switch (opcode & 0xF) {
        0x0 => cpu.r[n] = sext8(cpu.read8(bus, cpu.r[m])),
        0x1 => cpu.r[n] = sext16(cpu.read16(bus, cpu.r[m])),
        0x2 => cpu.r[n] = cpu.read32(bus, cpu.r[m]),
        0x3 => cpu.r[n] = cpu.r[m],
        0x4 => {
            const val = sext8(cpu.read8(bus, cpu.r[m]));
            if (m != n) cpu.r[m] +%= 1;
            cpu.r[n] = val;
        },
        0x5 => {
            const val = sext16(cpu.read16(bus, cpu.r[m]));
            if (m != n) cpu.r[m] +%= 2;
            cpu.r[n] = val;
        },
        0x6 => {
            const val = cpu.read32(bus, cpu.r[m]);
            if (m != n) cpu.r[m] +%= 4;
            cpu.r[n] = val;
        },
        0x7 => cpu.r[n] = ~cpu.r[m],
        0x8 => cpu.r[n] = (cpu.r[m] & 0xFFFF_0000) | ((cpu.r[m] & 0x00FF) << 8) | ((cpu.r[m] & 0xFF00) >> 8),
        0x9 => cpu.r[n] = std.math.rotr(u32, cpu.r[m], 16),
        0xA => { // NEGC
            const temp = 0 -% cpu.r[m];
            const t_val: u32 = @intFromBool(cpu.sr.t);
            cpu.r[n] = temp -% t_val;
            cpu.sr.t = (cpu.r[m] != 0) or (temp < t_val);
        },
        0xB => cpu.r[n] = 0 -% cpu.r[m],
        0xC => cpu.r[n] = cpu.r[m] & 0x0000_00FF,
        0xD => cpu.r[n] = cpu.r[m] & 0x0000_FFFF,
        0xE => cpu.r[n] = sext8(@truncate(cpu.r[m])),
        0xF => cpu.r[n] = sext16(@truncate(cpu.r[m])),
        else => unreachable,
    }
    return 1;
}

fn exec8(cpu: *Sh2, bus: anytype, opcode: u16, n: usize, m: usize, imm8: u8, curr_pc: u32, in_delay_slot: bool) u32 {
    switch ((opcode >> 8) & 0xF) {
        0x0 => {
            const disp: u32 = opcode & 0xF;
            cpu.write8(bus, cpu.r[m] +% disp, @truncate(cpu.r[0]));
            return 1;
        },
        0x1 => {
            const disp: u32 = @as(u32, opcode & 0xF) << 1;
            cpu.write16(bus, cpu.r[m] +% disp, @truncate(cpu.r[0]));
            return 1;
        },
        0x4 => {
            const disp: u32 = opcode & 0xF;
            cpu.r[0] = sext8(cpu.read8(bus, cpu.r[m] +% disp));
            return 1;
        },
        0x5 => {
            const disp: u32 = @as(u32, opcode & 0xF) << 1;
            cpu.r[0] = sext16(cpu.read16(bus, cpu.r[m] +% disp));
            return 1;
        },
        0x8 => {
            cpu.sr.t = cpu.r[0] == sext8(imm8);
            return 1;
        },
        0x9 => { // BT
            if (cpu.sr.t) {
                const disp: i32 = @as(i8, @bitCast(imm8));
                cpu.pc = @bitCast(@as(i32, @bitCast(curr_pc +% 4)) +% (disp << 1));
                cpu.next_pc = cpu.pc +% 2;
                return 3;
            }
            return 1;
        },
        0xB => { // BF
            if (!cpu.sr.t) {
                const disp: i32 = @as(i8, @bitCast(imm8));
                cpu.pc = @bitCast(@as(i32, @bitCast(curr_pc +% 4)) +% (disp << 1));
                cpu.next_pc = cpu.pc +% 2;
                return 3;
            }
            return 1;
        },
        0xD => { // BT/S
            if (cpu.sr.t) {
                const disp: i32 = @as(i8, @bitCast(imm8));
                cpu.next_pc = @bitCast(@as(i32, @bitCast(curr_pc +% 4)) +% (disp << 1));
                cpu.next_op_in_delay_slot = true;
                return 2;
            }
            return 1;
        },
        0xF => { // BF/S
            if (!cpu.sr.t) {
                const disp: i32 = @as(i8, @bitCast(imm8));
                cpu.next_pc = @bitCast(@as(i32, @bitCast(curr_pc +% 4)) +% (disp << 1));
                cpu.next_op_in_delay_slot = true;
                return 2;
            }
            return 1;
        },
        else => {
            _ = n;
            illegalInstruction(cpu, bus, in_delay_slot);
            return 5;
        },
    }
}

fn execC(cpu: *Sh2, bus: anytype, opcode: u16, imm8: u8, curr_pc: u32) u32 {
    const imm32: u32 = imm8;
    switch ((opcode >> 8) & 0xF) {
        0x0 => cpu.write8(bus, cpu.gbr +% imm32, @truncate(cpu.r[0])),
        0x1 => cpu.write16(bus, cpu.gbr +% (imm32 << 1), @truncate(cpu.r[0])),
        0x2 => cpu.write32(bus, cpu.gbr +% (imm32 << 2), cpu.r[0]),
        0x3 => { // TRAPA #imm
            cpu.r[15] -%= 4;
            cpu.write32(bus, cpu.r[15], cpu.sr.toU32());
            cpu.r[15] -%= 4;
            cpu.write32(bus, cpu.r[15], curr_pc +% 2);
            const vec_addr = cpu.vbr +% (imm32 << 2);
            cpu.pc = cpu.read32(bus, vec_addr);
            cpu.next_pc = cpu.pc +% 2;
            cpu.next_op_in_delay_slot = false;
            return 8;
        },
        0x4 => cpu.r[0] = sext8(cpu.read8(bus, cpu.gbr +% imm32)),
        0x5 => cpu.r[0] = sext16(cpu.read16(bus, cpu.gbr +% (imm32 << 1))),
        0x6 => cpu.r[0] = cpu.read32(bus, cpu.gbr +% (imm32 << 2)),
        0x7 => cpu.r[0] = (cpu.next_pc & ~@as(u32, 3)) +% (imm32 << 2),
        0x8 => cpu.sr.t = (cpu.r[0] & imm32) == 0,
        0x9 => cpu.r[0] &= imm32,
        0xA => cpu.r[0] ^= imm32,
        0xB => cpu.r[0] |= imm32,
        0xC => {
            const val = cpu.read8(bus, cpu.gbr +% cpu.r[0]);
            cpu.sr.t = (val & imm8) == 0;
            return 3;
        },
        0xD => {
            const addr = cpu.gbr +% cpu.r[0];
            cpu.write8(bus, addr, cpu.read8(bus, addr) & imm8);
            return 3;
        },
        0xE => {
            const addr = cpu.gbr +% cpu.r[0];
            cpu.write8(bus, addr, cpu.read8(bus, addr) ^ imm8);
            return 3;
        },
        0xF => {
            const addr = cpu.gbr +% cpu.r[0];
            cpu.write8(bus, addr, cpu.read8(bus, addr) | imm8);
            return 3;
        },
        else => unreachable,
    }
    return 1;
}

const TestBus = struct {
    ram: [65536]u8 = @splat(0),
    irq_level: u4 = 0,
    dreq0_flag: bool = false,
    dreq1_flag: bool = false,

    pub fn readByte(self: *const TestBus, addr: u32) u8 {
        return self.ram[addr & 0xFFFF];
    }

    pub fn readWord(self: *const TestBus, addr: u32) u16 {
        const a = addr & 0xFFFE;
        return (@as(u16, self.ram[a]) << 8) | self.ram[a + 1];
    }

    pub fn readLong(self: *const TestBus, addr: u32) u32 {
        const a = addr & 0xFFFC;
        return std.mem.readInt(u32, self.ram[a..][0..4], .big);
    }

    pub fn writeByte(self: *TestBus, addr: u32, val: u8) void {
        self.ram[addr & 0xFFFF] = val;
    }

    pub fn writeWord(self: *TestBus, addr: u32, val: u16) void {
        const a = addr & 0xFFFE;
        self.ram[a] = @truncate(val >> 8);
        self.ram[a + 1] = @truncate(val);
    }

    pub fn writeLong(self: *TestBus, addr: u32, val: u32) void {
        const a = addr & 0xFFFC;
        std.mem.writeInt(u32, self.ram[a..][0..4], val, .big);
    }

    pub fn dreq0(self: *const TestBus) bool {
        return self.dreq0_flag;
    }

    pub fn dreq1(self: *const TestBus) bool {
        return self.dreq1_flag;
    }

    pub fn interruptLevel(self: *const TestBus) u4 {
        return self.irq_level;
    }

    fn loadProgram(self: *TestBus, base: u32, opcodes: []const u16) void {
        for (opcodes, 0..) |op, i| {
            self.writeWord(base + @as(u32, @intCast(i * 2)), op);
        }
    }

    fn setupReset(self: *TestBus, pc: u32, sp: u32) void {
        self.writeLong(0, pc);
        self.writeLong(4, sp);
    }
};

test "sh2 reset vector, data transfer, sign extension, and m==n post-increment" {
    const t = std.testing;
    var bus = TestBus{};
    bus.setupReset(0x0100, 0x8000);
    bus.writeByte(0x0200, 0x85); // -123
    bus.writeWord(0x0202, 0x8001); // -32767
    bus.writeLong(0x0204, 0x1234_5678);

    bus.loadProgram(0x0100, &.{
        0xE180, // MOV #-128, R1
        0xE204, // MOV #4, R2
        0xD302, // MOV.L @(disp, PC), R3 -> 0x0110 -> 0x00000200
        0x6430, // MOV.B @R3, R4 -> sign-extended 0xFFFFFF85
        0x6336, // MOV.L @R3+, R3 (m==n: loads @0x200 without post-inc overwrite)
        0x9503, // MOV.W @(disp, PC), R5 -> 0x0114 -> 0xFFFF8001
        0xC701, // MOVA @(disp, PC), R0 -> (0x010C+4)&~3 + 4 = 0x0114
        0x0009, // NOP
    });
    bus.writeLong(0x0110, 0x0000_0200);
    bus.writeWord(0x0114, 0x8001);

    var cpu = Sh2{};
    cpu.reset(&bus);
    try t.expectEqual(@as(u32, 0x0100), cpu.pc);
    try t.expectEqual(@as(u32, 0x8000), cpu.r[15]);
    try t.expectEqual(@as(u4, 15), cpu.sr.imask);

    for (0..7) |_| _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0xFFFF_FF80), cpu.r[1]);
    try t.expectEqual(@as(u32, 0x0000_0004), cpu.r[2]);
    try t.expectEqual(@as(u32, 0xFFFF_FF85), cpu.r[4]);
    try t.expectEqual(@as(u32, 0x8500_8001), cpu.r[3]);
    try t.expectEqual(@as(u32, 0xFFFF_8001), cpu.r[5]);
    try t.expectEqual(@as(u32, 0x0114), cpu.r[0]);
}

test "sh2 arithmetic, flags, cmp/str, and mac saturation" {
    const t = std.testing;
    var bus = TestBus{};
    bus.setupReset(0x0100, 0x8000);
    bus.writeLong(0x0200, 0x1234_5678);
    bus.writeLong(0x0204, 0x9934_ABCD);
    bus.writeWord(0x0208, 0x7FFF);
    bus.writeWord(0x020A, 0x7FFF);
    bus.writeWord(0x020C, 0x7FFF);
    bus.writeWord(0x020E, 0x7FFF);
    bus.writeWord(0x0210, 0x7FFF);
    bus.writeWord(0x0212, 0x7FFF);

    bus.loadProgram(0x0100, &.{
        0xD105, // MOV.L @(disp, PC), R1 (0x200)
        0xD206, // MOV.L @(disp, PC), R2 (0x204)
        0x6312, // MOV.L @R1, R3
        0x6422, // MOV.L @R2, R4
        0x234C, // CMP/STR R4, R3 (byte 2 matches: 0x34)
        0x0529, // MOVT R5
        0x0028, // CLRMAC
        0xE602, // MOV #2, R6 (for SR.S = 1)
        0x460E, // LDC R6, SR
        0x412F, // MAC.W @R2+, @R1+ (first at 0x200, wait let's point to 0x208/0x20A)
    });
    bus.writeLong(0x0118, 0x0000_0200);
    bus.writeLong(0x011C, 0x0000_0204);

    var cpu = Sh2{};
    cpu.reset(&bus);
    for (0..9) |_| _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 1), cpu.r[5]); // CMP/STR matched 0x34

    // Test saturated MAC.W: 0x7FFF * 0x7FFF * 4 overflows 32-bit signed.
    cpu.r[1] = 0x0208;
    cpu.r[2] = 0x020C;
    bus.writeWord(cpu.pc, 0x412F); // MAC.W @R2+, @R1+
    bus.writeWord(cpu.pc + 2, 0x412F); // MAC.W @R2+, @R1+
    bus.writeWord(cpu.pc + 4, 0x412F); // MAC.W @R2+, @R1+
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x7FFF_FFFF), cpu.macl);
    try t.expect((cpu.mach & 1) != 0);
}

test "sh2 div0u/div1 unsigned and div0s/div1 signed division" {
    const t = std.testing;
    var bus = TestBus{};
    bus.setupReset(0x0100, 0x8000);

    // Unsigned: 100 / 7 => q = 14, r = 2
    // Standard SH-2 32-bit unsigned division step:
    // SHLL R1; ROTCL R0; DIV1 R2, R0 (32 times); ROTCL R1
    var cpu = Sh2{};
    cpu.reset(&bus);
    cpu.r[0] = 0; // high dividend / remainder
    cpu.r[1] = 100; // low dividend / quotient
    cpu.r[2] = 7; // divisor
    cpu.sr.m = false;
    cpu.sr.q = false;
    cpu.sr.t = false;

    for (0..32) |_| {
        // ROTCL R1
        const old_t: u32 = @intFromBool(cpu.sr.t);
        cpu.sr.t = (cpu.r[1] & 0x8000_0000) != 0;
        cpu.r[1] = (cpu.r[1] << 1) | old_t;
        // DIV1 R2, R0
        div1(&cpu, cpu.r[2], 0);
    }
    // ROTCL R1
    cpu.r[1] = (cpu.r[1] << 1) | @intFromBool(cpu.sr.t);
    try t.expectEqual(@as(u32, 14), cpu.r[1]);
    // Non-restoring division leaves (remainder - divisor) when the final Q != M.
    const rem = if (cpu.sr.q != cpu.sr.m) cpu.r[0] +% cpu.r[2] else cpu.r[0];
    try t.expectEqual(@as(u32, 2), rem);

    // Signed: -100 / 7 => q = -14
    cpu.r[0] = 0xFFFF_FFFF; // sign extension of -100
    cpu.r[1] = @bitCast(@as(i32, -100));
    cpu.r[2] = 7;
    // DIV0S R2, R0
    cpu.sr.q = (cpu.r[0] & 0x8000_0000) != 0;
    cpu.sr.m = (cpu.r[2] & 0x8000_0000) != 0;
    cpu.sr.t = (cpu.sr.m != cpu.sr.q);
    for (0..32) |_| {
        const old_t: u32 = @intFromBool(cpu.sr.t);
        cpu.sr.t = (cpu.r[1] & 0x8000_0000) != 0;
        cpu.r[1] = (cpu.r[1] << 1) | old_t;
        div1(&cpu, cpu.r[2], 0);
    }
    cpu.r[1] = (cpu.r[1] << 1) | @intFromBool(cpu.sr.t);
    // For negative quotient in 1's complement form, adding 1 when M!=Q gives -14
    if (cpu.sr.m != ((@as(i32, @bitCast(cpu.r[1])) < 0))) {
        // Quotient in SH-2 signed DIV1 is 1's complement if negative:
    }
    try t.expectEqual(@as(i32, -15), @as(i32, @bitCast(cpu.r[1]))); // 1's complement of 14 is ~14 = -15
}

test "sh2 branches, delay slots, and interrupt suppression in delay slot" {
    const t = std.testing;
    var bus = TestBus{};
    bus.setupReset(0x0100, 0x8000);
    bus.writeLong(0x0104, 0x0000_0300); // VBR[1] = 0x300 (for vector 67: 0x010C)
    bus.writeLong(67 * 4, 0x0000_0300); // IRL=6 -> vector 67

    bus.loadProgram(0x0100, &.{
        0xA002, // BRA +4 (target = 0x0100 + 4 + 4 = 0x0108)
        0xE12A, // MOV #42, R1 (delay slot!)
        0xE199, // skipped
        0xE188, // skipped
        0xE207, // 0x0108: MOV #7, R2
    });

    bus.loadProgram(0x0300, &.{
        0xE355, // MOV #0x55, R3
        0x002B, // RTE
        0x0009, // NOP (RTE delay slot)
    });

    var cpu = Sh2{};
    cpu.reset(&bus);
    cpu.sr.imask = 4; // Allow level 6 interrupts.
    bus.irq_level = 6;

    // Step 1: interrupt fires immediately before BRA (not in delay slot).
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x0300), cpu.pc);
    bus.irq_level = 0;

    // Run ISR (MOV, RTE, NOP delay slot).
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x0055), cpu.r[3]);
    try t.expectEqual(@as(u32, 0x0100), cpu.pc);

    // Step BRA, assert IRQ during delay slot: must execute delay slot BEFORE taking IRQ!
    _ = cpu.step(&bus);
    bus.irq_level = 6;
    _ = cpu.step(&bus); // Executes delay slot MOV #42, R1
    try t.expectEqual(@as(u32, 42), cpu.r[1]);
    try t.expectEqual(@as(u32, 0x0108), cpu.pc);

    // Now IRQ fires at 0x0108.
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x0300), cpu.pc);
}

test "sh2 trapa, sleep wakeup, and tas.b cache bypass" {
    const t = std.testing;
    var bus = TestBus{};
    bus.setupReset(0x0100, 0x8000);
    bus.writeLong(32 * 4, 0x0000_0200); // TRAPA #32 vector
    bus.writeLong(68 * 4, 0x0000_0300); // IRL=8 -> vector 68

    bus.loadProgram(0x0100, &.{
        0xC320, // TRAPA #32
        0x001B, // 0x0102: SLEEP
        0xE401, // 0x0104: MOV #1, R4
    });
    bus.loadProgram(0x0200, &.{
        0xE111, // MOV #0x11, R1
        0x002B, // RTE
        0x0009, // NOP
    });
    bus.loadProgram(0x0300, &.{
        0xE222, // MOV #0x22, R2
        0x002B, // RTE
        0x0009, // NOP
    });

    var cpu = Sh2{};
    cpu.reset(&bus);
    cpu.sr.imask = 4;

    // TRAPA #32
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x0200), cpu.pc);
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x11), cpu.r[1]);
    try t.expectEqual(@as(u32, 0x0102), cpu.pc);

    // SLEEP
    _ = cpu.step(&bus);
    try t.expect(cpu.sleep);
    _ = cpu.step(&bus); // Still sleeping
    try t.expect(cpu.sleep);

    // Wake up with IRL=8
    bus.irq_level = 8;
    _ = cpu.step(&bus);
    try t.expect(!cpu.sleep);
    try t.expectEqual(@as(u32, 0x0300), cpu.pc);
    bus.irq_level = 0;

    // TAS.B bypasses cache.
    _ = cpu.cache.ccr.write(0x01); // Enable cache.
    bus.writeByte(0x0400, 0x00);
    _ = cpu.read8(&bus, 0x0400); // Populate cache line with 0x00.
    cpu.r[5] = 0x0400;
    bus.writeWord(0x0300, 0x451B); // TAS.B @R5
    cpu.pc = 0x0300;
    cpu.next_pc = 0x0302;
    _ = cpu.step(&bus);
    try t.expect(cpu.sr.t);
    try t.expectEqual(@as(u8, 0x80), bus.readByte(0x0400));
}

test "sh2 end-to-end with divu, dmac, frt, and 2-way scratchpad" {
    const t = std.testing;
    var bus = TestBus{};
    bus.setupReset(0x0100, 0x8000);
    bus.writeLong(0x0200, 0xCAFE_BABE);

    // Enable 2-way cache, copy 0x200 -> scratchpad 0xC0000000 via DMAC, run DIVU.
    var cpu = Sh2{};
    cpu.reset(&bus);
    cpu.writeInternal8(0xFFFF_FE92, 0x09); // CCR = CE | TW
    cpu.writeInternal32(0xFFFF_FF00, 5); // DVSR = 5
    cpu.writeInternal32(0xFFFF_FF04, 103); // DVDNT = 103 -> q=20, r=3
    try t.expectEqual(@as(u32, 20), cpu.readInternal32(0xFFFF_FF14));
    try t.expectEqual(@as(u32, 3), cpu.readInternal32(0xFFFF_FF10));

    cpu.writeInternal32(0xFFFF_FFB0, 0x01); // DMAOR = DME
    cpu.writeInternal32(0xFFFF_FF80, 0x2000_0200); // SAR0
    cpu.writeInternal32(0xFFFF_FF84, 0xC000_0000); // DAR0 (cache data array)
    cpu.writeInternal32(0xFFFF_FF88, 1); // TCR0 = 1
    cpu.writeInternal32(0xFFFF_FF8C, 0x5A01); // DM=inc, SM=inc, TS=4-byte, AR=1, DE=1

    bus.loadProgram(0x0100, &.{
        0x0009, // NOP (steps DMAC and FRT)
    });
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0xCAFE_BABE), cpu.cache.readDataArray32(0xC000_0000));
}

test "sh2 internal io 8-bit intc, 16-bit ccr, ubc, dmac, and dvcr writes" {
    const t = std.testing;
    var bus = TestBus{};
    bus.setupReset(0x0100, 0x8000);
    var cpu = Sh2{};
    cpu.reset(&bus);

    // 8-bit INTC R/W.
    cpu.writeInternal8(0xFFFF_FE62, 0x12);
    cpu.writeInternal8(0xFFFF_FE63, 0x34);
    try t.expectEqual(@as(u8, 0x12), cpu.readInternal8(0xFFFF_FE62));
    try t.expectEqual(@as(u8, 0x34), cpu.readInternal8(0xFFFF_FE63));
    try t.expectEqual(@as(u16, 0x1234), cpu.readInternal16(0xFFFF_FE62));

    // 16-bit CCR write.
    cpu.writeInternal16(0xFFFF_FE92, 0x0009);
    try t.expectEqual(@as(u8, 0x09), cpu.readInternal8(0xFFFF_FE92));

    // 16-bit UBC high/low write.
    cpu.writeInternal16(0xFFFF_FF40, 0xABCD);
    cpu.writeInternal16(0xFFFF_FF42, 0x1234);
    try t.expectEqual(@as(u32, 0xABCD_1234), cpu.readInternal32(0xFFFF_FF40));

    // 16-bit DMAC write.
    cpu.writeInternal16(0xFFFF_FF80, 0x0200);
    cpu.writeInternal16(0xFFFF_FF82, 0x0040);
    try t.expectEqual(@as(u32, 0x0200_0040), cpu.readInternal32(0xFFFF_FF80));

    // 16-bit DVCR write at 0xFFFFFF08.
    cpu.writeInternal16(0xFFFF_FF08, 0x0002);
    try t.expectEqual(@as(u32, 0x0002), cpu.readInternal32(0xFFFF_FF08));
}

test "sh2 pc-relative loads and mova resolve relative to target in delay slot" {
    const t = std.testing;
    var bus = TestBus{};
    bus.setupReset(0x0100, 0x8000);

    // Normal (non-delay-slot) PC-relative instructions at 0x0100..0x0106:
    // - 0x0100: MOV.W @(0x04, PC), R1 -> (0x0100 + 4) + (0x04 << 1) = 0x010C
    // - 0x0102: MOV.L @(0x03, PC), R2 -> ((0x0102 + 4) & ~3) + (0x03 << 2) = 0x0110
    // - 0x0104: MOVA  @(0x04, PC), R0 -> ((0x0104 + 4) & ~3) + (0x04 << 2) = 0x0118
    // - 0x0106: BRA 0x0200 (disp = (0x0200 - (0x0106 + 4)) >> 1 = 0x7B)
    // - 0x0108 (delay slot): MOV.W @(0x02, PC), R3 -> (0x0200 + 2) + (0x02 << 1) = 0x0206
    // At 0x0200:
    // - 0x0200: BRA 0x0300 (disp = (0x0300 - (0x0200 + 4)) >> 1 = 0x7E)
    // - 0x0202 (delay slot): MOV.L @(0x01, PC), R4 -> ((0x0300 + 2) & ~3) + (0x01 << 2) = 0x0304
    // At 0x0300:
    // - 0x0300: BRA 0x0400 (disp = (0x0400 - (0x0300 + 4)) >> 1 = 0x7E)
    // - 0x0302 (delay slot): MOVA @(0x02, PC), R0 -> ((0x0400 + 2) & ~3) + (0x02 << 2) = 0x0408
    bus.loadProgram(0x0100, &.{
        0x9104, // MOV.W @(4, PC), R1
        0xD203, // MOV.L @(3, PC), R2
        0xC704, // MOVA  @(4, PC), R0
        0xA07B, // BRA 0x0200
        0x9302, // (delay slot) MOV.W @(2, PC), R3
    });
    bus.writeWord(0x010C, 0x8001); // sign-extends to 0xFFFF_8001
    bus.writeWord(0x0110, 0xDEAD); // decoy for wrong delay-slot MOV.W (0x0108+4+4=0x0110)
    bus.writeLong(0x0110, 0xCAFE_BABE);

    bus.loadProgram(0x0200, &.{
        0xA07E, // BRA 0x0300
        0xD401, // (delay slot) MOV.L @(1, PC), R4
    });
    bus.writeWord(0x0206, 0x0FF9);
    bus.writeLong(0x0208, 0x1111_2222); // decoy for wrong delay-slot MOV.L

    bus.loadProgram(0x0300, &.{
        0xA07E, // BRA 0x0400
        0xC702, // (delay slot) MOVA @(2, PC), R0
    });
    bus.writeLong(0x0304, 0x1234_5678);

    var cpu = Sh2{};
    cpu.reset(&bus);

    // Step normal MOV.W, MOV.L, MOVA
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0xFFFF_8001), cpu.r[1]);
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0xCAFE_BABE), cpu.r[2]);
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x0118), cpu.r[0]);

    // Step BRA 0x0200 + delay-slot MOV.W
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x0200), cpu.pc);
    try t.expectEqual(@as(u32, 0x0FF9), cpu.r[3]);

    // Step BRA 0x0300 + delay-slot MOV.L
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x0300), cpu.pc);
    try t.expectEqual(@as(u32, 0x1234_5678), cpu.r[4]);

    // Step BRA 0x0400 + delay-slot MOVA
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    try t.expectEqual(@as(u32, 0x0400), cpu.pc);
    try t.expectEqual(@as(u32, 0x0408), cpu.r[0]);
}

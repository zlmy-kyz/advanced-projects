// 三级流水的乘法器，顺便做不常用的位操作（clz ctz cpop rol ror min max orc.b rev8 bset bclr binv bext）
// E1 末尾锁存操作数，E2 算部分积，E3 出结果。寄存器的位置和 DSP48 的 A/B、P 寄存器对应。
module mul_unit import rv_pkg::*; (
  input  logic        clk,
  input  logic [31:0] insn, a, b,            // E1
  output logic [31:0] y                      // E3
);
  // ---- E1 → E2 ----
  // 操作数放两份：ra、rb 给位操作；al、ah、bl、bh 给乘法，整个收进 DSP 的输入寄存器。
  // keep 不能去掉：合成一份的话，综合会把 DSP 的输入寄存器往后挪，整个乘法挤进 E1，E1 多出 3 ns。
  // al、ah 在不是乘法时清零，bl、bh 不清：两边的控制不一样，综合就没法把它们一起挪到乘法器后面去（那样 E1 多 1.5 ns）
  (* keep = "true" *) logic [31:0] ra, rb;
  logic signed [17:0] al, ah, bl, bh;        // 低 16 位无符号，高 16 位按指令带符号扩展
  logic        asg, bsg;
  logic [4:0]  amt, rs;                      // 循环右移几位
  logic        ism1, lo1;                    // 是乘法；取低 32 位
  logic        s_mm, s_ro, s_cz, s_pc, s_rv, s_sb, s_bx;     // 位操作选哪个（独热，都是 0 = orc.b）
  logic        ctz, uns, mxs;
  logic [4:0]  bn;                           // 单比特指令：第几位
  logic [1:0]  bop;                          // 1 置位 2 清零 3 取反
  assign amt = insn[5] ? b[4:0] : insn[24:20];
  assign asg = (insn[14:12] == 3'd1 || insn[14:12] == 3'd2) & a[31];
  assign bsg = (insn[14:12] == 3'd1) & b[31];
  always_ff @(posedge clk) begin
    ra   <= a; rb <= b;
    if (insn[31:25] == 7'h01 && insn[5]) begin al <= {2'b00, a[15:0]}; ah <= {{2{asg}}, a[31:16]}; end
    else                                 begin al <= '0; ah <= '0; end
    bl   <= {2'b00, b[15:0]}; bh <= {{2{bsg}}, b[31:16]};
    rs   <= insn[14] ? amt : -amt;                             // rol = 右转 32-n
    ism1 <= insn[31:25] == 7'h01 && insn[5];
    lo1  <= insn[14:12] == 3'd0;
    s_mm <= insn[5] && insn[31:25] == 7'h05;
    s_ro <= (insn[5] || insn[14]) && insn[31:25] == 7'h30;
    s_cz <= !insn[5] && !insn[14] && insn[31:25] == 7'h30 && !insn[21];
    s_pc <= !insn[5] && !insn[14] && insn[31:25] == 7'h30 && insn[21];
    s_rv <= !insn[5] && insn[14] && insn[31:25] == 7'h34;
    s_sb <= !insn[14] && (insn[31:25] == 7'h14 || insn[31:25] == 7'h24 || insn[31:25] == 7'h34);
    s_bx <= insn[14] && insn[31:25] == 7'h24;
    bn   <= amt; bop <= insn[30:29];
    ctz  <= insn[20];
    uns  <= insn[12]; mxs <= insn[13];
  end
  // ---- E2：四个部分积。中间两个直接加在一起（两个 DSP 用专用级联线连着）----
  logic signed [35:0] pll, phh;
  logic signed [36:0] mid;
  (* use_dsp = "yes" *) logic signed [35:0] mid1;
  assign mid1 = al * bh;
  logic        lo_q, hi_q;
  logic [31:0] bit_y, bit_q;
  logic [5:0]  lz, pc, cnt_q;                // clz ctz cpop 的结果，算得最久，单独放
  always_ff @(posedge clk) begin
    pll <= al * bl; mid <= mid1 + ah * bl; phh <= ah * bh;
    lo_q  <= ism1 && lo1;
    hi_q  <= ism1 && !lo1;
    bit_q <= (ism1 || s_cz || s_pc) ? '0 : bit_y;
    cnt_q <= ({6{s_cz}} & lz) | ({6{s_pc}} & pc);
  end
  // ---- E3：错开 16 位相加，低 16 位不用加 ----
  // 用普通逻辑：放进 DSP 的话后面没有输出寄存器，光出来就要 2 ns
  (* use_dsp = "no" *) logic [47:0] top;
  assign top = {phh[31:0], pll[31:16]} + 48'(mid);
  assign y = bit_q | {26'd0, cnt_q} | ({32{lo_q}} & {top[15:0], pll[15:0]}) | ({32{hi_q}} & top[47:16]);

  // ---- 位操作，在 E2 算 ----
  logic [31:0] x, mn, ro, sb;
  logic        lt;
  always_comb begin
    for (int i = 0; i < 32; i++) x[i] = ctz ? ra[31-i] : ra[i];              // ctz = 反转以后 clz
    lz = 6'd32;
    for (int i = 0; i < 32; i++) if (x[i]) lz = 6'd31 - 6'(i);
    pc = '0;
    for (int i = 0; i < 32; i++) pc = pc + 6'(ra[i]);
    ro = 32'({ra, ra} >> rs);
    lt = {ra[31] ^ ~uns, ra[30:0]} < {rb[31] ^ ~uns, rb[30:0]};
    mn = (lt ^ mxs) ? ra : rb;
    for (int i = 0; i < 32; i++) sb[i] = bn == 5'(i) ? bop[0] & ~(bop[1] & ra[i]) : ra[i];
    bit_y = s_mm ? mn : s_ro ? ro : s_rv ? {ra[7:0], ra[15:8], ra[23:16], ra[31:24]}
          : s_sb ? sb : s_bx ? {31'd0, ra[bn]} : {{8{|ra[31:24]}}, {8{|ra[23:16]}}, {8{|ra[15:8]}}, {8{|ra[7:0]}}};
  end
endmodule

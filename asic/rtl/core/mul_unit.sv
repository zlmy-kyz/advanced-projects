// 三级流水的乘法器，顺便做不常用的位操作（clz ctz cpop rol ror min max orc.b rev8 bset bclr binv bext）
// E1 末尾锁存操作数；E2：基 4 Booth 编码出 17 个部分积，进位保留加法器压缩成两行，再把低 32 位加完；E3：加高 32 位。
module mul_unit import rv_pkg::*; (
  input  logic        clk,
  input  logic [31:0] insn, a, b,            // E1
  output logic [31:0] y                      // E3
);
  // ---- E1 → E2 ----
  logic [31:0] ra, rb;
  logic        asg, bsg, as;                 // 有符号并且是负数
  logic [16:0] b1, b2, bneg;                 // 乘数的 Booth 编码：1 倍、2 倍、取负。在 E1 就编好，E2 少一段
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
    as   <= asg;
    for (int i = 0; i < 17; i++) begin
      logic [2:0] t;
      t = 3'({bsg, bsg, b, 1'b0} >> (2 * i));
      b1[i]   <= t[1] ^ t[0];
      b2[i]   <= t == 3'b011 || t == 3'b100;
      bneg[i] <= t[2] && t != 3'b111;
    end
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
  // ---- E2：部分积、压缩、低半边的加法 ----
  localparam int NP = 17;
  logic [NP:0][63:0] row;
  logic [63:0]       cs, cc;                 // 两行，和就是乘积（模 2^64）
  always_comb begin
    logic [32:0] mx;                         // 被乘数，33 位有符号
    logic [63:0] k;
    mx = {as, ra};
    k = '0;
    for (int i = 0; i < NP; i++) begin
      logic [33:0] p;
      p   = (({34{b1[i]}} & {mx[32], mx}) | ({34{b2[i]}} & {mx, 1'b0})) ^ {34{bneg[i]}};
      row[i] = 64'({!p[33], p[32:0]}) << (2 * i);          // 符号扩展的办法：最高位取反，再统一加一个常数
      k = k - (64'd1 << (33 + 2 * i));
    end
    row[NP] = k;
    for (int i = 0; i < NP; i++) row[NP][2*i] = bneg[i];     // 取反加一的那个一。常数 k 只有第 33 位以上才不是 0
  end
  csa_tree #(.N(NP + 1), .WD(64)) u_csa (.d(row), .s(cs), .c(cc));
  logic [32:0] lsum;
  logic [31:0] lq, hs, hc;
  logic        cy;
  assign lsum = {1'b0, cs[31:0]} + {1'b0, cc[31:0]};
  logic        lo_q, hi_q;
  logic [31:0] bit_y, bit_q;
  logic [5:0]  lz, pc, cnt_q;                // clz ctz cpop 的结果，算得最久，单独放
  always_ff @(posedge clk) begin
    {cy, lq} <= lsum; hs <= cs[63:32]; hc <= cc[63:32];
    lo_q  <= ism1 && lo1;
    hi_q  <= ism1 && !lo1;
    bit_q <= (ism1 || s_cz || s_pc) ? '0 : bit_y;
    cnt_q <= ({6{s_cz}} & lz) | ({6{s_pc}} & pc);
  end
  // ---- E3 ----
  logic [31:0] hsum;
  assign hsum = hs + hc + 32'(cy);
  assign y = bit_q | {26'd0, cnt_q} | ({32{lo_q}} & lq) | ({32{hi_q}} & hsum);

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

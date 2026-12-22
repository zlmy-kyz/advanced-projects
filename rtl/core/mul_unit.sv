// 三级流水的乘法器，顺便做不常用的位操作（clz ctz cpop rol ror min max orc.b rev8）
// E1 末尾锁存操作数，E2 算部分积，E3 出结果。寄存器的位置和 DSP48 的 A/B、M 寄存器对应。
module mul_unit import rv_pkg::*; (
  input  logic        clk,
  input  logic [31:0] insn, a, b,            // E1
  output logic [31:0] y                      // E3
);
  // ---- E1 → E2 ----
  logic [32:0] ra, rb;
  logic [31:0] ri;
  always_ff @(posedge clk) begin
    ra <= {(insn[14:12] == 3'd1 || insn[14:12] == 3'd2) & a[31], a};
    rb <= {(insn[14:12] == 3'd1) & b[31], b};
    ri <= insn;
  end
  // ---- E2：四个部分积，低 16 位无符号，高 17 位有符号 ----
  logic signed [35:0] pll, plh, phl, phh;
  logic signed [17:0] al, ah, bl, bh;
  assign al = {2'b00, ra[15:0]}; assign ah = {ra[32], ra[32:16]};
  assign bl = {2'b00, rb[15:0]}; assign bh = {rb[32], rb[32:16]};
  logic        lo_q, ism_q;
  logic [31:0] bit_y, bit_q;
  always_ff @(posedge clk) begin
    pll <= al * bl; plh <= al * bh; phl <= ah * bl; phh <= ah * bh;
    lo_q  <= ri[14:12] == 3'd0;
    ism_q <= ri[31:25] == 7'h01 && ri[5];
    bit_q <= bit_y;
  end
  // ---- E3 ----
  logic signed [63:0] p;
  logic signed [36:0] mid;
  assign mid = plh + phl;
  assign p = {phh[31:0], pll[31:0]} + 64'($signed({mid, 16'd0}));
  assign y = !ism_q ? bit_q : lo_q ? p[31:0] : p[63:32];

  // ---- 位操作，在 E2 算 ----
  logic [31:0] x, rv, mn, ro;
  logic [5:0]  lz, pc;
  logic [4:0]  rs;
  logic        lt;
  always_comb begin
    x = ra[31:0];
    for (int i = 0; i < 32; i++) rv[i] = x[31-i];
    if (ri[20]) x = rv;                                        // ctz = 反转以后 clz
    lz = 6'd32;
    for (int i = 0; i < 32; i++) if (x[i]) lz = 6'd31 - 6'(i);
    pc = '0;
    for (int i = 0; i < 32; i++) pc = pc + 6'(ra[i]);
    rs = ri[5] ? rb[4:0] : ri[24:20];
    if (!ri[14]) rs = -rs;                                     // rol = 右转 32-n
    ro = 32'({ra[31:0], ra[31:0]} >> rs);
    lt = ri[12] ? ra[31:0] < rb[31:0] : $signed(ra[31:0]) < $signed(rb[31:0]);
    mn = (lt ^ ri[13]) ? ra[31:0] : rb[31:0];
    if (ri[5]) bit_y = ri[31:25] == 7'h05 ? mn : ro;
    else if (!ri[14]) bit_y = ri[21] ? {26'd0, pc} : {26'd0, lz};
    else case (ri[31:25])
      7'h30:   bit_y = ro;
      7'h34:   bit_y = {ra[7:0], ra[15:8], ra[23:16], ra[31:24]};
      default: bit_y = {{8{|ra[31:24]}}, {8{|ra[23:16]}}, {8{|ra[15:8]}}, {8{|ra[7:0]}}};
    endcase
  end
endmodule

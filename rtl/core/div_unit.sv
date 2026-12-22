// 除法器：先对齐最高位，再一拍一位。周期数 = 商的位数 + 3
module div_unit (
  input  logic        clk, rst,
  input  logic        start,
  input  logic [2:0]  f3,                    // 4 div 5 divu 6 rem 7 remu
  input  logic [31:0] a, b,
  output logic        busy,
  output logic        done,                  // 结果有效，保持到 ack
  input  logic        ack,
  output logic [31:0] y
);
  typedef enum logic [1:0] { IDLE, ALIGN, RUN, FIN } st_e;
  st_e st;
  logic [31:0] r, d, q;
  logic        nq, nr, rem;
  logic [5:0]  n;
  function automatic logic [5:0] clz(input logic [31:0] v);
    clz = 6'd32;
    for (int i = 0; i < 32; i++) if (v[i]) clz = 6'd31 - 6'(i);
  endfunction
  logic [5:0]  zr, zd;
  logic [32:0] diff;
  always_ff @(posedge clk) begin zr <= clz(r); zd <= clz(d); end
  logic wait1;
  assign diff = {1'b0, r} - {1'b0, d};
  assign busy = st != IDLE;
  assign done = st == FIN;
  assign y    = rem ? (nr ? -r : r) : (nq ? -q : q);
  always_ff @(posedge clk) begin
    if (rst) begin st <= IDLE; wait1 <= 1'b0; end
    else case (st)
      IDLE: if (start) begin
        r   <= (!f3[0] && a[31]) ? -a : a;
        d   <= (!f3[0] && b[31]) ? -b : b;
        nq  <= !f3[0] && (a[31] ^ b[31]) && b != 0;
        nr  <= !f3[0] && a[31];
        rem <= f3[1];
        q   <= '0;
        wait1 <= 1'b1;
        st  <= ALIGN;
      end
      ALIGN: begin
        wait1 <= 1'b0;
        if (!wait1) begin
          if (d == 0) begin q <= '1; st <= FIN; end         // 除以 0：商全 1，余数 = 被除数
          else if (zd < zr) st <= FIN;                       // 被除数更小：商 0
          else begin d <= d << (zd - zr); n <= zd - zr; st <= RUN; end
        end
      end
      RUN: begin
        q <= {q[30:0], ~diff[32]};
        if (!diff[32]) r <= diff[31:0];
        d <= d >> 1;
        n <= n - 6'd1;
        if (n == 0) st <= FIN;
      end
      FIN: if (ack) st <= IDLE;
    endcase
  end
endmodule

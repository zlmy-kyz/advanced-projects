// 核的外设口 → APB3 主设备，带地址译码。没有外设的地址读出 0，不报错
module apb_bridge #(parameter int N = 3, parameter logic [N-1:0][31:0] BASE = '0, parameter logic [N-1:0][31:0] MASK = '0) (
  input  logic               clk, rst,
  input  logic               req, we,
  input  logic [31:0]        addr, wdata,
  input  logic [3:0]         wstrb,
  output logic               ack,
  output logic [31:0]        rdata,
  output logic [N-1:0]       psel,
  output logic               penable, pwrite,
  output logic [31:0]        paddr, pwdata,
  output logic [3:0]         pstrb,
  input  logic [N-1:0]       pready,
  input  logic [N-1:0][31:0] prdata
);
  typedef enum logic [1:0] { IDLE, SETUP, ACCESS, RESP } st_e;
  st_e st;
  logic        rdy;
  logic [31:0] rd;
  always_comb begin
    rdy = psel == '0;
    rd  = '0;
    for (int i = 0; i < N; i++) if (psel[i]) begin rdy = pready[i]; rd = prdata[i]; end
  end
  assign penable = st == ACCESS;
  assign ack     = st == RESP;
  always_ff @(posedge clk) begin
    if (rst) begin st <= IDLE; psel <= '0; end
    else case (st)
      IDLE: if (req) begin
        st <= SETUP;
        for (int i = 0; i < N; i++) psel[i] <= (addr & MASK[i]) == BASE[i];
      end
      SETUP:  st <= ACCESS;
      ACCESS: if (rdy) begin st <= RESP; psel <= '0; end
      RESP:   st <= IDLE;
    endcase
    if (st == IDLE) begin paddr <= addr; pwdata <= wdata; pstrb <= wstrb; pwrite <= we; end
    if (st == ACCESS) rdata <= rd;
  end
endmodule

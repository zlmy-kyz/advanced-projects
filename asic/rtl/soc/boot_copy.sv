// 上电以后 SRAM 里没有内容：复位结束先把 ROM 里的下载程序拷到 RAM 最顶上 4KB，拷完才放 CPU 取指（busy = 0）。
// 借用协处理器的访存通道，写请求一次一个字。整个过程约 4 拍一个字，1000 拍。
module boot_copy import rv_pkg::*; #(parameter logic [31:0] DST = 32'h8000_F000, parameter int N = 240) (
  input  logic        clk, rst,
  output logic        busy,
  output logic        valid,
  input  logic        ready,
  output logic [31:0] addr, data
);
  typedef enum logic [2:0] { READ, REQ, NEXT, DRAIN, DONE } st_e;
  st_e         st;
  logic [7:0]  i;
  logic [31:0] rd;
  boot_rom u_rom (.a(i), .d(rd));
  assign busy  = st != DONE;
  assign valid = st == REQ;
  assign addr  = {DST[31:10], i, 2'b00};
  always_ff @(posedge clk) begin
    data <= rd;
    if (rst) begin st <= READ; i <= '0; end
    else case (st)
      READ:    st <= REQ;                          // 这一拍 data 锁存 ROM 的输出
      REQ:     if (ready) st <= NEXT;
      NEXT:    if (i == 8'(N - 1)) begin st <= DRAIN; i <= '0; end else begin i <= i + 8'd1; st <= READ; end
      DRAIN:   begin i <= i + 8'd1; if (&i[4:0]) st <= DONE; end      // 等最后一次写真的落到 RAM
      default: ;
    endcase
  end
endmodule

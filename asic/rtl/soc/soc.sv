// SoC 顶层（和 FPGA 型号无关）
//   0x0200_0000  CLINT     0x1000_0000  UART     0x1000_1000  GPIO / 系统信息
//   0x8000_0000  RAM 64KB，最顶上 4KB 是串口下载程序，复位从那里开始
module soc import rv_pkg::*; #(
  parameter logic [31:0] CLK_HZ   = 100_000_000,
  parameter int          BAUD     = 115200,
  parameter logic [31:0] RESET_PC = 32'h8000_F000,
  parameter bit          BOOT     = 1'b1          // 复位后先从 ROM 拷下载程序。仿真直接往 RAM 里装程序时关掉
) (
  input  logic          clk, rst,
  input  logic          clk_m,                   // SRAM 的时钟，和 clk 同频，比它早到（见 rtl/top/chip.sv）
  input  logic          uart_rxd,
  output logic          uart_txd,
  input  logic [3:0]    btn,
  input  logic [1:0]    sw,
  output logic [3:0]    led,
  output trace_t [W-1:0] trc,
  output logic          trc_trap,
  output logic [31:0]   trc_trap_pc,
  output logic [5:0]    trc_trap_cause,
  output logic          trc_lwb,
  output logic [4:0]    trc_lwb_rd,
  output logic [31:0]   trc_lwb_data
);
  logic                   im_req, im_cf, dm_re;
  logic [3:0][RAM_AW-5:0] im_addr;
  logic [3:0][31:0]       im_rdata;
  logic [3:0][3:0]        dm_we;
  logic [RAM_AW-3:0]      dm_addr;
  logic [31:0]            dm_wdata;
  logic [31:0]            dm_q;
  tcm u_ram (.*);

  logic                   bus_req, bus_we, bus_ack;
  logic [31:0]            bus_addr, bus_wdata, bus_rdata;
  logic [3:0]             bus_wstrb;
  logic                   nice_req_valid, nice_req_ready, nice_rsp_valid, nice_rsp_ready;
  logic                   nice_mem_req_valid, nice_mem_req_ready, nice_mem_req_read, nice_mem_rsp_valid, nice_mem_rsp_ready;
  logic [31:0]            nice_req_inst, nice_req_rs1, nice_req_rs2, nice_rsp_rdat, nice_mem_req_addr, nice_mem_req_wdata, nice_mem_rsp_rdata;
  logic [ITAGW-1:0]       nice_req_itag, nice_rsp_itag;
  logic [3:0]             nice_mem_req_wmask;
  logic                   msip, mtip, meip;
  logic [63:0]            mtime;
  // 协处理器的访存请求；开机拷贝时换成 boot_copy 的
  logic        nq_valid, nq_ready, nq_read, bc_busy, bc_valid;
  logic [31:0] nq_addr, nq_wdata, bc_addr, bc_data;
  logic [3:0]  nq_wmask;
  nice_sobel u_nice (.nice_mem_req_valid(nq_valid), .nice_mem_req_ready(nq_ready), .nice_mem_req_read(nq_read), .nice_mem_req_addr(nq_addr),
    .nice_mem_req_wdata(nq_wdata), .nice_mem_req_wmask(nq_wmask), .*);
  if (BOOT) begin : g_boot
    boot_copy #(.DST(RESET_PC)) u_bc (.clk, .rst, .busy(bc_busy), .valid(bc_valid), .ready(nice_mem_req_ready), .addr(bc_addr), .data(bc_data));
  end else begin : g_noboot
    assign bc_busy = 1'b0; assign bc_valid = 1'b0; assign bc_addr = '0; assign bc_data = '0;
  end
  assign nice_mem_req_valid = bc_busy ? bc_valid : nq_valid;
  assign nice_mem_req_read  = !bc_busy && nq_read;
  assign nice_mem_req_addr  = bc_busy ? bc_addr : nq_addr;
  assign nice_mem_req_wdata = bc_busy ? bc_data : nq_wdata;
  assign nice_mem_req_wmask = bc_busy ? 4'hF : nq_wmask;
  assign nq_ready = nice_mem_req_ready && !bc_busy;
  core #(.RESET_PC(RESET_PC)) u_core (.hold(bc_busy), .*);

  logic [2:0]        psel, pready;
  logic              penable, pwrite;
  logic [31:0]       paddr, pwdata;
  logic [3:0]        pstrb;
  logic [2:0][31:0]  prdata;
  apb_bridge #(.N(3),
    .BASE({32'h0200_0000, 32'h1000_1000, 32'h1000_0000}),
    .MASK({32'hFFFF_0000, 32'hFFFF_F000, 32'hFFFF_F000})) u_apb (
    .clk, .rst, .req(bus_req), .we(bus_we), .addr(bus_addr), .wdata(bus_wdata), .wstrb(bus_wstrb), .ack(bus_ack), .rdata(bus_rdata),
    .psel, .penable, .pwrite, .paddr, .pwdata, .pstrb, .pready, .prdata);
  // 随频率变的常数只有两个：可读的频率值、串口分频的复位值
  localparam logic [31:0] k_hz  = CLK_HZ;
  localparam logic [15:0] k_div = 16'((int'(CLK_HZ) + BAUD / 2) / BAUD - 1);
  uart u_uart (.clk, .rst, .div_rst(k_div), .psel(psel[0]), .penable, .pwrite, .paddr(paddr[7:0]), .pwdata, .pready(pready[0]), .prdata(prdata[0]),
    .rxd(uart_rxd), .txd(uart_txd), .irq(meip));
  gpio u_gpio (.clk, .rst, .clk_hz(k_hz), .psel(psel[1]), .penable, .pwrite, .paddr(paddr[7:0]), .pwdata, .pready(pready[1]), .prdata(prdata[1]), .btn, .sw, .led);
  clint u_clint (.clk, .rst, .psel(psel[2]), .penable, .pwrite, .paddr(paddr[15:0]), .pwdata, .pready(pready[2]), .prdata(prdata[2]), .msip, .mtip, .mtime);
endmodule

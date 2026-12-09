`timescale 1ns/1ps

// ============================================================
// 1. Boot ROM：扩容至 64 条指令
// ============================================================
module boot_rom (
  input  wire [5:0]  pc,
  output wire [31:0] instr
);
  reg [31:0] mem [0:63];
  assign instr = mem[pc];
endmodule

// ============================================================
// 2. 极简 32 位 CPU（升级：SW/LW 支持偏移地址，新增 BEQ 轮询指令）
//    指令格式：[31:28]op | [27:24]rd | [23:20]rs | [19:16]0 | [15:0]imm
// ============================================================
module tiny_cpu (
  input  wire        clk,
  input  wire        rst_n,
  output reg  [5:0]  pc,
  input  wire [31:0] instr,
  output reg         bus_req,
  output reg         bus_we,
  output reg  [31:0] bus_addr,
  output reg  [31:0] bus_wdata,
  input  wire [31:0] bus_rdata,
  input  wire        bus_ready
);
  localparam S_FETCH = 1'b0, S_BUS = 1'b1;

  reg        state;
  reg [31:0] r [0:3];
  reg [1:0]  lw_rd;

  wire [3:0]  op  = instr[31:28];
  wire [1:0]  rd  = instr[25:24];
  wire [1:0]  rs  = instr[21:20];
  wire [15:0] imm = instr[15:0];

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pc <= 6'd0; state <= S_FETCH;
      bus_req <= 1'b0; bus_we <= 1'b0; bus_addr <= 32'd0; bus_wdata <= 32'd0;
      lw_rd <= 2'd0;
      r[0] <= 32'd0; r[1] <= 32'd0; r[2] <= 32'd0; r[3] <= 32'd0;
    end else if (state == S_FETCH) begin
      case (op)
        4'h1: begin // LUI rd, imm
          if (rd != 2'd0) r[rd] <= {imm, 16'h0000};
          pc <= pc + 6'd1;
        end
        4'h2: begin // ADDI rd, rs, imm
          if (rd != 2'd0) r[rd] <= r[rs] + {16'h0000, imm};
          pc <= pc + 6'd1;
        end
        4'h3: begin // SW rd, imm(rs) -> 向地址 (r[rs] + imm) 写 r[rd]
          bus_req   <= 1'b1;
          bus_we    <= 1'b1;
          bus_addr  <= r[rs] + {16'h0000, imm};
          bus_wdata <= r[rd];
          state     <= S_BUS;
        end
        4'h4: begin // LW rd, imm(rs) -> 从地址 (r[rs] + imm) 读入 r[rd]
          bus_req  <= 1'b1;
          bus_we   <= 1'b0;
          bus_addr <= r[rs] + {16'h0000, imm};
          lw_rd    <= rd;
          state    <= S_BUS;
        end
        4'h5: begin // BNE rd, rs, target_pc
          if (r[rd] != r[rs]) pc <= instr[5:0];
          else                pc <= pc + 6'd1;
        end
        4'h6: begin // BEQ rd, rs, target_pc（新增：用于轮询等待状态位）
          if (r[rd] == r[rs]) pc <= instr[5:0];
          else                pc <= pc + 6'd1;
        end
        4'hF: pc <= pc; // HALT
        default: pc <= pc + 6'd1;
      endcase
    end else begin // S_BUS
      if (bus_ready) begin
        if (!bus_we && lw_rd != 2'd0) r[lw_rd] <= bus_rdata;
        bus_req <= 1'b0;
        bus_we  <= 1'b0;
        pc      <= pc + 6'd1;
        state   <= S_FETCH;
      end
    end
  end
endmodule

// ============================================================
// 3. 片上 SRAM（0x0000_0000 ~ 0x0000_00FF）
// ============================================================
module sram (
  input  wire        clk,
  input  wire        sel,
  input  wire        req,
  input  wire        we,
  input  wire [31:0] addr,
  input  wire [31:0] wdata,
  output wire [31:0] rdata
);
  reg [31:0] mem [0:63];
  assign rdata = mem[addr[7:2]];

  always @(posedge clk) begin
    if (sel && req && we) mem[addr[7:2]] <= wdata;
  end
endmodule

// ============================================================
// 4. 新增：真实定时器外设（0x1000_0000 ~ 0x1000_000F）
// ============================================================
module simple_timer (
  input  wire        clk,
  input  wire        rst_n,
  input  wire        sel,
  input  wire        req,
  input  wire        we,
  input  wire [31:0] addr,
  input  wire [31:0] wdata,
  output reg  [31:0] rdata
);
  localparam ADDR_CTRL = 4'h0; // 0x00: [0] EN (RW)
  localparam ADDR_LOAD = 4'h4; // 0x04: 重装值 (RW)
  localparam ADDR_VAL  = 4'h8; // 0x08: 当前值 (RO 只读)
  localparam ADDR_STAT = 4'hC; // 0x0C: [0] DONE 溢出标志 (W1C 写1清零)

  reg        reg_en;
  reg [31:0] reg_load;
  reg [31:0] reg_val;
  reg        reg_done;

  wire wr_en = sel && req && we;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_en   <= 1'b0;
      reg_load <= 32'd0;
      reg_val  <= 32'd0;
      reg_done <= 1'b0;
    end else begin
      // 1. 硬件倒计时逻辑
      if (reg_en) begin
        if (reg_val > 32'd1) begin
          reg_val <= reg_val - 32'd1;
        end else begin
          reg_val  <= 32'd0;
          reg_done <= 1'b1; // 倒计时结束，置位状态标志
          reg_en   <= 1'b0; // 单次模式自动停止
        end
      end

      // 2. 总线写寄存器逻辑
      if (wr_en) begin
        case (addr[3:0])
          ADDR_CTRL: reg_en <= wdata[0];
          ADDR_LOAD: begin
            reg_load <= wdata;
            reg_val  <= wdata; // 写重装值时同步载入当前计数值
          end
          ADDR_VAL:  ;         // RO 只读属性：直接忽略软件写操作
          ADDR_STAT: begin
            if (wdata[0]) reg_done <= 1'b0; // W1C：仅写 1 清零，写 0 保持不变
          end
          default: ;
        endcase
      end
    end
  end

  // 寄存器读多路复用
  always @(*) begin
    case (addr[3:0])
      ADDR_CTRL: rdata = {31'd0, reg_en};
      ADDR_LOAD: rdata = reg_load;
      ADDR_VAL:  rdata = reg_val;
      ADDR_STAT: rdata = {31'd0, reg_done};
      default:   rdata = 32'd0;
    endcase
  end
endmodule

// ============================================================
// 5. SoC 顶层：精准地址译码 + 挂载 Timer + 总线错误信号 bus_err
// ============================================================
module mini_soc (
  input wire clk,
  input wire rst_n
);
  wire [5:0]  pc;
  wire [31:0] instr;
  wire        bus_req, bus_we;
  wire [31:0] bus_addr, bus_wdata, bus_rdata;
  wire [31:0] sram_rdata, timer_rdata;

  // --- 片上总线精准地址译码器 ---
  wire sram_sel  = (bus_addr[31:8] == 24'h0000_00);  // 0x0000_0000 ~ 0x0000_00FF
  wire timer_sel = (bus_addr[31:4] == 28'h1000_000); // 0x1000_0000 ~ 0x1000_000F
  wire ctrl_sel  = (bus_addr       == 32'h2000_0000);// 0x2000_0000
  wire bus_ready = 1'b1;

  // 非法地址译码错误（类似 AXI DECERR / APB PSLVERR）
  wire bus_err   = bus_req && !(sram_sel || timer_sel || ctrl_sel);

  // 读数据多路复用：未命中任何外设时，由默认错误从设备返回 0xBAD0_ADD0
  assign bus_rdata = sram_sel  ? sram_rdata  :
                     timer_sel ? timer_rdata :
                     32'hBAD0_ADD0;

  boot_rom u_rom (.pc(pc), .instr(instr));

  tiny_cpu u_cpu (
    .clk(clk), .rst_n(rst_n),
    .pc(pc), .instr(instr),
    .bus_req(bus_req), .bus_we(bus_we),
    .bus_addr(bus_addr), .bus_wdata(bus_wdata),
    .bus_rdata(bus_rdata), .bus_ready(bus_ready)
  );

  sram u_sram (
    .clk(clk), .sel(sram_sel), .req(bus_req), .we(bus_we),
    .addr(bus_addr), .wdata(bus_wdata), .rdata(sram_rdata)
  );

  simple_timer u_timer (
    .clk(clk), .rst_n(rst_n),
    .sel(timer_sel), .req(bus_req), .we(bus_we),
    .addr(bus_addr), .wdata(bus_wdata), .rdata(timer_rdata)
  );
endmodule

module qspi_master (
    input CLK_I,
    input RST_I,

    // WISHBONE
    input [31:0] ADR_I,
    input [31:0] DAT_I,
    output reg [31:0] DAT_O,
    input WE_I,
    input STB_I,
    input CYC_I,
    output reg ACK_O,

    // QSPI interface
    inout qspi_io0,
    inout qspi_io1,
    inout qspi_io2,
    inout qspi_io3,
    output reg qspi_clk,
    output reg qspi_cs_n
);

// runtime flow--
// 1. On reset, CPU fetches from RO XIP flash.
// 2. Minimal loader runs from flash: initializes stack, configures peripherals.
// 3. Loader copies OS, app, or interpreter from flash to RAM.
// 4. Jumps to RAM, runs full system from there.
// 5. Flash becomes data source or filesystem.


// Internal IO
reg qspi_dq_oe;
reg [3:0] qspi_dq_out;
wire [3:0] qspi_dq_in;

assign qspi_io0 = qspi_dq_oe ? qspi_dq_out[0] : 1'bz;
assign qspi_io1 = qspi_dq_oe ? qspi_dq_out[1] : 1'bz;
assign qspi_io2 = qspi_dq_oe ? qspi_dq_out[2] : 1'bz;
assign qspi_io3 = qspi_dq_oe ? qspi_dq_out[3] : 1'bz;

assign qspi_dq_in = {qspi_io3, qspi_io2, qspi_io1, qspi_io0};

// FSM state
reg [2:0] state;
reg [7:0] bit_cnt;
reg [31:0] tx_shift_reg;
reg [31:0] rx_shift_reg;
reg [31:0] tx_data;
reg [31:0] rx_data;
reg busy, done;
reg quad_en;

localparam IDLE     = 3'd0,
           LOAD     = 3'd1,
           TRANSFER = 3'd2,
           DONE     = 3'd3;

// Bus decode
localparam REG_CTRL  = 4'h0;
localparam REG_TXDAT = 4'h4;
localparam REG_STAT  = 4'h8;
localparam REG_RXDAT = 4'hC;

always @(posedge CLK_I or negedge RST_I) begin
    if (!RST_I) begin
        state <= IDLE;
        busy <= 0;
        done <= 0;
        qspi_clk <= 0;
        qspi_cs_n <= 1;
        qspi_dq_out <= 4'b0000;
        qspi_dq_oe <= 0;
        ACK_O <= 0;
        rx_data <= 0;
    end 
    else begin
        ACK_O <= 0;
        done <= 0;

        case (state)
            IDLE: begin
                qspi_cs_n <= 1;
                qspi_clk <= 0;
                if (STB_I && CYC_I && WE_I && ADR_I[3:0] == REG_CTRL) begin
                    quad_en <= DAT_I[1];
                    if (DAT_I[0]) begin
                        busy <= 1;
                        state <= LOAD;
                        ACK_O <= 1;
                    end
                end else if (STB_I && CYC_I && !WE_I) begin
                    ACK_O <= 1;
                    case (ADR_I[3:0])
                        REG_CTRL:  DAT_O <= {29'b0, busy, quad_en, 1'b0};
                        REG_STAT:  DAT_O <= {31'b0, done};
                        REG_RXDAT: DAT_O <= rx_data;
                        default:   DAT_O <= 32'b0;
                    endcase
                end
            end

            LOAD: begin
                if (STB_I && CYC_I && WE_I && ADR_I[3:0] == REG_TXDAT) begin
                    tx_data <= DAT_I;
                    tx_shift_reg <= DAT_I;
                    rx_shift_reg <= 32'b0;
                    bit_cnt <= quad_en ? 8 : 32;
                    qspi_cs_n <= 0;
                    qspi_dq_oe <= 1;
                    state <= TRANSFER;
                    ACK_O <= 1;
                end
            end

            TRANSFER: begin
                qspi_clk <= ~qspi_clk;
                if (qspi_clk == 0) begin
                    // Falling edge: output data
                    if (bit_cnt == 0) begin
                        state <= DONE;
                    end else begin
                        bit_cnt <= bit_cnt - (quad_en ? 4 : 1);
                        if (quad_en)
                            qspi_dq_out <= tx_shift_reg[31:28];
                        else
                            qspi_dq_out <= {3'b000, tx_shift_reg[31]};
                        tx_shift_reg <= tx_shift_reg << (quad_en ? 4 : 1);
                    end
                end else begin
                    // Rising edge: sample input
                    if (bit_cnt != 0) begin
                        if (quad_en)
                            rx_shift_reg <= {rx_shift_reg[27:0], qspi_dq_in};
                        else
                            rx_shift_reg <= {rx_shift_reg[30:0], qspi_dq_in[0]};
                    end
                end
            end

            DONE: begin
                busy <= 0;
                done <= 1;
                rx_data <= rx_shift_reg;
                qspi_cs_n <= 1;
                qspi_dq_oe <= 0;
                state <= IDLE;
            end
        endcase
    end
end

endmodule

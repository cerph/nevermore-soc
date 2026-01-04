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

// ---------------------------------------------------------
// FLASH MEMORY (128 MiB)
// ---------------------------------------------------------
// 0x09C0_0000   [ User Data            ] 100 MiB [RW]
// 0x0940_0000   [ Static Data          ] 8   MiB [RO]
// 0x0840_0000   [ Text/ firmware       ] 16  MiB [RO] [XIP]
// 0x0800_0000   [ Reserved/ bootloader ] 4   MiB [RO] [XIP]
// ---------------------------------------------------------

wire is_boot   = (ADR_I[31:22] == 10'b0100_0000_00); // 0x0800_0000 – 0x083F_FFFF
wire is_text   = (ADR_I[31:24] >= 8'h84) && (ADR_I[31:24] <= 8'h93);
wire is_static = (ADR_I[31:24] >= 8'h94) && (ADR_I[31:24] <= 8'h9B);
wire is_user   = (ADR_I[31:24] >= 8'h9C) && (ADR_I[31:24] <= 8'hBF);
endmodule


module qspi_ctrl (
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
reg xip_en; // Added for XIP enable

wire [31:0] flash_rel_addr = ADR_I - XIP_FLASH_BASE;

localparam IDLE           = 3'd0;
localparam TRANSFER       = 3'd1;
localparam DONE           = 3'd2;
localparam XIP_READ_CMD   = 3'd3;
localparam XIP_READ_DATA  = 3'd4;

// Bus decode
localparam REG_BASE_ADDR = 32'h0000_4000;
localparam REG_CTRL  = 4'h0;
localparam REG_TXDAT = 4'h4;
localparam REG_STAT  = 4'h8;
localparam REG_RXDAT = 4'hC;

// Flash-Specific Parameters (Based on your provided flash map)
// XIP Region: 0x0800_0000 (Reserved/bootloader) to 0x093F_FFFF (Text/firmware end)
// Total XIP size: 4 MiB + 16 MiB = 20 MiB
localparam XIP_FLASH_BASE     = 32'h08000000;
localparam XIP_FLASH_SIZE     = 32'h01400000; // 20 MiB (20 * 1024 * 1024 = 20971520 = 0x1400000)

// These values are examples and MUST be verified with your specific QSPI flash memory datasheet.
localparam XIP_READ_COMMAND   = 8'hEB;       // Example: Quad Fast Read command
localparam XIP_COMMAND_BITS   = 8;
localparam XIP_ADDRESS_BITS   = 27;           // Common for 16MB/128Mbit flashes (2^24 = 16M locations)
localparam XIP_DUMMY_BITS     = 8;            // Example: 8 dummy bits for Quad Fast Read

// write internal registers
always @(posedge CLK_I) begin
    if (STB_I && CYC_I && WE_I && (ADR_I[31:4] == (REG_BASE_ADDR[31:4]))) begin
        case (ADR_I[3:0])
            REG_TXDAT: begin
                tx_data <= DAT_I;
            end
        endcase
    end
end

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
        xip_en <= 0; // Initialize XIP enable to off
        tx_data <= 0; // Initialize tx_data
    end
    else begin
        ACK_O <= 0; // Default to no ACK unless specifically asserted
        done <= 0;  // done bit only set when transfer completes

        case (state)
            IDLE: begin
                qspi_cs_n <= 1;
                qspi_clk <= 0;

                // Handle Wishbone transaction
                if (STB_I && CYC_I) begin
                    if (WE_I) begin // Wishbone Write
                        if (ADR_I[31:4] == (REG_BASE_ADDR[31:4])) begin
                            // Write to internal registers
                            ACK_O <= 1;
                            case (ADR_I[3:0])
                                REG_CTRL: begin
                                    quad_en <= DAT_I[1];
                                    xip_en <= DAT_I[2]; // Control XIP enable via DAT_I[2]
                                    if (DAT_I[0]) begin // Start bit asserted
                                        busy <= 1;
                                        tx_shift_reg <= tx_data; // Load data from tx_data register
                                        rx_shift_reg <= 32'b0;
                                        bit_cnt <= quad_en ? 8 : 32; // Assuming 8 bits for command in quad, 32 for full word in single
                                        qspi_cs_n <= 0;
                                        qspi_dq_oe <= 1;
                                        state <= TRANSFER; // Directly transition to TRANSFER
                                    end
                                end
                                // REG_TXDAT write handled in the separate always block
                                default: begin
                                    // Handle writes to other potential future registers, or ignore
                                end
                            endcase
                        end
                    end else begin // Wishbone Read
                        // Handle XIP read requests if enabled and within XIP address range
                        if (xip_en && ADR_I >= XIP_FLASH_BASE && ADR_I < (XIP_FLASH_BASE + XIP_FLASH_SIZE)) begin
                            // Initialize for XIP read sequence: Command, Address, Dummy
                            tx_shift_reg <= {XIP_READ_COMMAND, flash_rel_addr[26:0], {XIP_DUMMY_BITS{1'b0}}};
                            bit_cnt <= XIP_COMMAND_BITS + XIP_ADDRESS_BITS + XIP_DUMMY_BITS;
                            qspi_cs_n <= 0;
                            qspi_dq_oe <= 1; // Output for command/address/dummy
                            state <= XIP_READ_CMD; // Transition to XIP command phase
                            ACK_O <= 0; // ACK will be asserted after data is received
                        end
                        // Handle read from internal registers
                        else if (ADR_I[31:4] == (REG_BASE_ADDR[31:4])) begin
                            ACK_O <= 1;
                            case (ADR_I[3:0])
                                REG_CTRL:  DAT_O <= {28'b0, xip_en, busy, quad_en, 1'b0};
                                REG_STAT:  DAT_O <= {31'b0, done};
                                REG_RXDAT: DAT_O <= rx_data;
                                default:   DAT_O <= 32'b0;
                            endcase
                        end
                        // If it's a read to another memory region not handled by this QSPI master,
                        // or an unmapped read within this peripheral's assumed space.
                        else begin
                            ACK_O <= 1;
                            DAT_O <= 32'b0; // Default for unhandled reads
                        end
                    end
                end
            end // end IDLE state

            // Note: LOAD state is removed, its logic is integrated into IDLE or dedicated always block

            TRANSFER: begin
                qspi_clk <= ~qspi_clk;
                if (qspi_clk == 0) begin // Falling edge: output data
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
                end else begin // Rising edge: sample input
                    if (bit_cnt != 0) begin
                        if (quad_en)
                            rx_shift_reg <= {rx_shift_reg[27:0], qspi_dq_in};
                        else
                            rx_shift_reg <= {rx_shift_reg[30:0], qspi_dq_in[0]};
                    end
                end
            end

            XIP_READ_CMD: begin
                qspi_clk <= ~qspi_clk;
                if (qspi_clk == 0) begin // Falling edge: output command/address/dummy
                    if (bit_cnt == 0) begin
                        // All command/address/dummy bits sent, switch to receive data
                        qspi_dq_oe <= 0; // Switch to input for data reception
                        bit_cnt <= 32; // Expecting 32 bits of data for Wishbone
                        rx_shift_reg <= 32'b0; // Clear RX shift register
                        state <= XIP_READ_DATA;
                    end else begin
                        // Output command/address/dummy bits
                        if (quad_en) // Assuming command/address/dummy are also quad if quad_en
                            qspi_dq_out <= tx_shift_reg[31:28];
                        else
                            qspi_dq_out <= {3'b000, tx_shift_reg[31]};
                        tx_shift_reg <= tx_shift_reg << (quad_en ? 4 : 1);
                        bit_cnt <= bit_cnt - (quad_en ? 4 : 1);
                    end
                end else begin
                    // Rising edge: no input sampling during command/address/dummy phase
                end
            end

            XIP_READ_DATA: begin
                qspi_clk <= ~qspi_clk;
                if (qspi_clk == 1) begin // Rising edge: sample input data
                    if (bit_cnt != 0) begin
                        if (quad_en)
                            rx_shift_reg <= {rx_shift_reg[27:0], qspi_dq_in};
                        else
                            rx_shift_reg <= {rx_shift_reg[30:0], qspi_dq_in[0]};
                        bit_cnt <= bit_cnt - (quad_en ? 4 : 1);
                    end
                end else begin // Falling edge
                    if (bit_cnt == 0) begin
                        // Data reception complete
                        DAT_O <= rx_shift_reg; // Output the received data
                        ACK_O <= 1; // Assert ACK for Wishbone
                        qspi_cs_n <= 1; // Deassert chip select
                        state <= IDLE;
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
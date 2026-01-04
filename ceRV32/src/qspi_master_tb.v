`timescale 1ns/1ps

`ifndef DEFINE_ME
    `include "qspi_master.v"
`endif

module tb_wishbone_qspi_master;

reg CLK_I;
reg RST_I;
reg [31:0] ADR_I;
reg [31:0] DAT_I;
wire [31:0] DAT_O;
reg WE_I;
reg STB_I;
reg CYC_I;
wire ACK_O;

wire qspi_clk;
wire qspi_cs_n;
wire qspi_io0;
wire qspi_io1;
wire qspi_io2;
wire qspi_io3;

reg [3:0] slave_out;
reg slave_drive;
wire [3:0] slave_in;

assign qspi_io0 = slave_drive ? slave_out[0] : 1'bz;
assign qspi_io1 = slave_drive ? slave_out[1] : 1'bz;
assign qspi_io2 = slave_drive ? slave_out[2] : 1'bz;
assign qspi_io3 = slave_drive ? slave_out[3] : 1'bz;

assign slave_in = {qspi_io3, qspi_io2, qspi_io1, qspi_io0};

qspi_master dut (
    .CLK_I(CLK_I),
    .RST_I(RST_I),
    .ADR_I(ADR_I),
    .DAT_I(DAT_I),
    .DAT_O(DAT_O),
    .WE_I(WE_I),
    .STB_I(STB_I),
    .CYC_I(CYC_I),
    .ACK_O(ACK_O),
    .qspi_io0(qspi_io0),
    .qspi_io1(qspi_io1),
    .qspi_io2(qspi_io2),
    .qspi_io3(qspi_io3),
    .qspi_clk(qspi_clk),
    .qspi_cs_n(qspi_cs_n)
);

reg [31:0] read_data;

task wb_write;
    input [31:0] addr;
    input [31:0] data;
    begin
        @(posedge CLK_I);
        ADR_I <= addr;
        DAT_I <= data;
        WE_I <= 1;
        STB_I <= 1;
        CYC_I <= 1;
        wait (ACK_O == 1);
        @(posedge CLK_I);
        WE_I <= 0;
        STB_I <= 0;
        CYC_I <= 0;
    end
endtask

task wb_read;
    input [31:0] addr;
    output [31:0] data;
    begin
        @(posedge CLK_I);
        ADR_I <= addr;
        WE_I <= 0;
        STB_I <= 1;
        CYC_I <= 1;
        wait (ACK_O == 1);
        @(posedge CLK_I);
        data <= DAT_O;
        STB_I <= 0;
        CYC_I <= 0;
    end
endtask

initial begin
    CLK_I = 0;
    forever #5 CLK_I = ~CLK_I;
end

initial begin : test_main
    integer i;
    RST_I = 1;
    WE_I = 0;
    STB_I = 0;
    CYC_I = 0;
    ADR_I = 0;
    DAT_I = 0;
    slave_out = 4'b0000;
    slave_drive = 0;
    #40;
    RST_I = 0;

    wb_write(32'h00, 32'h00000003);
    wb_write(32'h04, 32'hA5A5A5A5);

    for (i = 0; i < 50; i = i + 1) begin
        wb_read(32'h08, read_data);
        if (read_data[0])
            disable test_main;
        #10;
    end

    wb_read(32'h0C, read_data);
    $display("Received: %h", read_data);
    $finish;
end

reg [31:0] slave_data;
integer bit_cnt;

initial begin
    slave_data = 32'hDEADBEEF;
    bit_cnt = 0;
end

always @(negedge qspi_clk) begin
    if (!qspi_cs_n) begin
        slave_drive <= 1;
        if (bit_cnt < 32) begin
            slave_out <= slave_data[31:28];
            slave_data <= slave_data << 4;
            bit_cnt = bit_cnt + 4;
        end
    end else begin
        slave_drive <= 0;
        bit_cnt = 0;
        slave_data = 32'hDEADBEEF;
    end
end

endmodule
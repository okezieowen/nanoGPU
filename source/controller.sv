`timescale 1ns/1ps

module controller #(
    // parameter int NUM_CHANNELS = 2,
    parameter int NUM_BANKS    = 4,
    parameter int NUM_ROWS     = 8,
    parameter int NUM_SUBWORDS  = MEM_BITS / DATA_BITS,

    parameter int NUM_SLOTS     = 4,

    parameter int MEM_BITS     = 64,
    parameter int DATA_BITS    = 16,
    parameter int TAG_BITS     = 3,

    // parameter int CHANNEL_BITS  = $clog2(NUM_CHANNELS),
    parameter int BANK_BITS     = $clog2(NUM_BANKS),
    parameter int ROW_BITS      = $clog2(NUM_ROWS),
    parameter int SUBWORD_BITS   = $clog2(NUM_SUBWORDS),
    parameter int BYTE_BITS = $clog2(DATA_BITS / 8),
    parameter int SLOT_BITS     = $clog2(NUM_SLOTS),
    
    parameter int MEM_ADDR_BITS   = BANK_BITS + ROW_BITS + SUBWORD_BITS + BYTE_BITS
    // parameter int MEM_ADDR_BITS   = CHANNEL_BITS + BANK_BITS + ROW_BITS + SUBWORD_BITS
)(
    input logic clk,
    input logic rstn,
    
    // From LSU
    input logic                     mem_read_en,
    input logic                     mem_write_en,
    input logic [MEM_ADDR_BITS-1:0]    mem_addr,
    input logic [MEM_BITS-1:0]     wdata_in,
    input logic [NUM_SUBWORDS-1:0]  subword_mask_in,
    input logic [TAG_BITS-1:0]     lsu_tag_in,

    // Feedback from memory
    // input logic [NUM_CHANNELS-1:0] [MEM_BITS-1:0]  rdata_in,
    // input logic [NUM_CHANNELS-1:0]                  rdata_valid_mask,
    // input logic [NUM_CHANNELS-1:0]                  req_ready_mask,
    // input logic [NUM_CHANNELS-1:0] [TAG_BITS-1:0]  mem_tag_in,

    input logic [MEM_BITS-1:0]  rdata_in,
    input logic                   rdata_valid,
    input logic                   req_ready,
    input logic [TAG_BITS-1:0]  mem_tag_in,

    // To memory
    // output logic [NUM_CHANNELS-1:0]                     req_valid_mask,
    // output logic [NUM_CHANNELS-1:0]                     req_type,
    // output logic [NUM_CHANNELS-1:0] [BANK_BITS-1:0]     req_bank,
    // output logic [NUM_CHANNELS-1:0] [ROW_BITS-1:0]      req_row,
    // output logic [NUM_CHANNELS-1:0] [MEM_BITS-1:0]     wdata_out,
    // output logic [NUM_CHANNELS-1:0] [NUM_SUBWORDS-1:0]  subword_mask_out,
    // output logic [NUM_CHANNELS-1:0] [TAG_BITS-1:0]     lsu_tag_out,
    
    // To memory
    output logic                     req_valid_mask,
    output logic                      req_type,
    output logic [BANK_BITS-1:0]     req_bank,
    output logic [ROW_BITS-1:0]      req_row,
    output logic [MEM_BITS-1:0]     wdata_out,
    output logic [NUM_SUBWORDS-1:0]  subword_mask_out,
    output logic [TAG_BITS-1:0]     lsu_tag_out,
    
    // To LSU
    output logic                    mem_ready,
    output logic [MEM_BITS-1:0]    rdata_out,
    output logic                    rdata_out_valid,
    output logic [TAG_BITS-1:0]    mem_tag_out
);

    localparam logic CMD_READ  = 1'b0;
    localparam logic CMD_WRITE = 1'b1;

    // localparam int CH_LSB   = SUBWORD_BITS;

    localparam int SUBWORD_LSB = BYTE_BITS;
    // localparam int BANK_LSB = CH_LSB + CHANNEL_BITS;
    localparam int ROW_LSB = SUBWORD_BITS + BYTE_BITS;
    localparam int BANK_LSB = ROW_BITS + SUBWORD_BITS + BYTE_BITS;
    // localparam int ROW_LSB  = BANK_LSB + BANK_BITS;
    // localparam int NUM   = ROW_BITS + SUBWORD_BITS;

    // logic [CHANNEL_BITS-1:0]    decoded_channel;
    logic [BANK_BITS-1:0]       decoded_bank;
    logic [ROW_BITS-1:0]        decoded_row;

    // Decode aligned physical address
    // assign decoded_channel = mem_addr[CH_LSB   +: CHANNEL_BITS];
    assign decoded_bank    = mem_addr[BANK_LSB +: BANK_BITS];
    assign decoded_row     = mem_addr[ROW_LSB  +: ROW_BITS];
    // assign decoded_bank    = mem_addr[6:5];
    // assign decoded_row     = mem_addr[4:2];

    // Is the selected channel ready to accept requests?
    // assign mem_ready = req_ready_mask[decoded_channel];
    assign mem_ready = req_ready;

    // Route signals to the right channel
    // assign req_bank = {NUM_CHANNELS{decoded_bank}};
    // assign req_row  = {NUM_CHANNELS{decoded_row}};
    assign req_bank = decoded_bank;
    assign req_row  = decoded_row;

    always @(*) begin
        // Defaults
        // for(int i = 0; i < NUM_CHANNELS; i++) begin
        //     req_valid_mask[i]   = '0;
        //     req_type[i]         = '0;
        //     wdata_out[i]        = '0;
        //     subword_mask_out[i] = '0;
        //     lsu_tag_out[i]      = '0;
        // end

        req_valid_mask   = '0;
        req_type         = '0;
        wdata_out        = '0;
        subword_mask_out = '0;
        lsu_tag_out      = '0;

        // Route incoming requests to appropriate channel in memory
        if (mem_write_en) begin
            // req_valid_mask[decoded_channel]     = 1'b1;
            // req_type[decoded_channel]           = CMD_WRITE;
            // wdata_out[decoded_channel]          = wdata_in;
            // subword_mask_out[decoded_channel]   = subword_mask_in;
            req_valid_mask    = 1'b1;
            req_type          = CMD_WRITE;
            wdata_out          = wdata_in;
            subword_mask_out   = subword_mask_in;
        end else if (mem_read_en) begin
            // req_valid_mask[decoded_channel]     = 1'b1;
            // req_type[decoded_channel]           = CMD_READ;
            // lsu_tag_out[decoded_channel]        = lsu_tag_in;
            req_valid_mask     = 1'b1;
            req_type           = CMD_READ;
            lsu_tag_out        = lsu_tag_in;
        end
    end

    // Route returning responses back to LSU
    always @(*) begin
        // Defaults
        rdata_out       = '0;
        mem_tag_out     = '0;
        rdata_out_valid = '0;
        
        if (rdata_valid) begin
            rdata_out       = rdata_in;
            rdata_out_valid = 1'b1;
            mem_tag_out     = mem_tag_in;
        end
        
        // if (rdata_valid_mask[0]) begin
        //     rdata_out       = rdata_in[0];
        //     mem_tag_out     = mem_tag_in[0];
        //     rdata_out_valid = 1'b1;
        // end else if (rdata_valid_mask[1]) begin
        //     rdata_out       = rdata_in[1];
        //     mem_tag_out     = mem_tag_in[1];
        //     rdata_out_valid = 1'b1;
        // end        
    end
endmodule
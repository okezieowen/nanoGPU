`timescale 1ns/1ps

// Partial leading one detector for a nibble
module lod_4bit(
    input   logic   [3:0]   nibble_in,
    output  logic           one_present,
    output  logic   [1:0]   position
);
    always @(*) begin
        one_present = |nibble_in;

        casex (nibble_in)
            4'b1xxx: position = 2'd3;
            4'b01xx: position = 2'd2;
            4'b001x: position = 2'd1;
            4'b0001: position = 2'd0;
            default: position = 2'd0;
        endcase
    end
endmodule

// Full leading one detector for full 16 bit value
module lod(
    input   logic   [15:0]  data_in,
    output  logic   [3:0]   bit_pos
);   
    logic   [3:0]   op;
    logic   [7:0]   pos;

    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin: lod_group
            lod_4bit my_lod(
                .nibble_in(data_in[((i * 4) + 3) : (i * 4)]),
                .one_present(op[i]),
                .position(pos[((i * 2) + 1) : (i * 2)])
            );
        end
    endgenerate

    always @(*) begin
        casex (op)
            4'b1xxx: bit_pos = {2'b11, pos[7:6]};
            4'b01xx: bit_pos = {2'b10, pos[5:4]};
            4'b001x: bit_pos = {2'b01, pos[3:2]};
            4'b0001: bit_pos = {2'b00, pos[1:0]};
            default: bit_pos = 4'b0000;
        endcase
    end
endmodule
`timescale 1ns / 1ps
// Q8.8 format is used, so input values should between -128 and 127.99609375
module add(
    input   logic   signed  [15:0]  A,
    input   logic   signed  [15:0]  B,
    output  logic                   overflow,
    output  logic   signed  [15:0]  add_result
);

    localparam logic [15:0] MIN_16BIT_VALUE = 16'sh8000;
    localparam logic [15:0] MAX_16BIT_VALUE = 16'sh7FFF;

    always @(*) begin
        // Defaults to avoid latching
        overflow    = 1'b0;
        add_result  = 16'h00_00;

        add_result = A + B;
        overflow = (~(A[15] ^ B[15])) & (A[15] ^ add_result[15]);

        // Saturate output to prevent wraparound
        if (overflow) begin
            if(!add_result[15]) begin
                // Overflowed from negative to postive, so saturate at MIN_16BIT_VALUE
                add_result = MIN_16BIT_VALUE;   // -128.0;
            end else begin
                // Overflowed from positive to negative - saturate at MAX_16BIT_VALUE
                add_result = MAX_16BIT_VALUE;   // +127.99609375
            end
        end
    end
endmodule

// Q8.8 format is used, so input values should between -128 and 127.99609375
module sub(
    input   logic   signed  [15:0]  A,
    input   logic   signed  [15:0]  B,
    output  logic                   overflow,
    output  logic   signed  [15:0]  sub_result
);

    localparam logic [15:0] MIN_16BIT_VALUE = 16'sh8000;
    localparam logic [15:0] MAX_16BIT_VALUE = 16'sh7FFF;

    always @(*) begin
        // Defaults to avoid latching
        overflow    = 1'b0;
        sub_result  = 16'h00_00;        
        
        sub_result = A - B;
        overflow = (A[15] ^ B[15]) & (A[15] ^ sub_result[15]);

        // Saturate output to prevent wraparound
        if (overflow) begin
            if(!sub_result[15]) begin
                // Overflowed from negative to postive, so saturate at MIN_16BIT_VALUE
                sub_result = MIN_16BIT_VALUE;   // -128.0;                        
            end else begin
                // Overflowed from positive to negative - saturate at MAX_16BIT_VALUE
                sub_result = MAX_16BIT_VALUE;   // +127.99609375                        
            end
        end
    end
endmodule

// Q8.8 format is used, so input values should between -128 and 127.99609375
module mul(
    input   logic   signed  [15:0]  A,
    input   logic   signed  [15:0]  B,
    output  logic                   overflow,
    output  logic   signed  [15:0]  mul_result
);

    localparam logic [15:0] MIN_16BIT_VALUE = 16'sh8000;
    localparam logic [15:0] MAX_16BIT_VALUE = 16'sh7FFF;
    
    // Intermediate 32-bit register to capture the full product array
    logic signed [31:0] product_q_16_16;

    // Intermediate 32-bit register to hold rounded and truncated product
    logic signed [31:0] product_q_8_8;

    always @(*) begin
        // Raw product is in Q16.16 format
        product_q_16_16 = A * B;
        
        // Add/subtract 128 and convert Q16.16 back to Q8.8 by shifting right 8 bits.
        if (product_q_16_16 >= 0) begin
            product_q_8_8 = (product_q_16_16 + 32'sd128) >>> 8;
        end else begin
            product_q_8_8 = (product_q_16_16 - 32'sd128) >>> 8;    
        end

        // Bitshift to the right by 8 bits (Divide by 256) 
        mul_result = product_q_8_8[15:0];

        // Check for overflow
        overflow  = (product_q_8_8[31:16] != {16{product_q_8_8[15]}});

        // Saturate to prevent wraparound
        if (overflow) begin
            if (product_q_8_8 > 0)
                mul_result = MAX_16BIT_VALUE;
            else
                mul_result = MIN_16BIT_VALUE;
        end
    end
endmodule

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

// Fractional bit count: 8 bits
module div(
    input   logic   signed  [15:0]  A,
    input   logic   signed  [15:0]  B,
    output  logic                   overflow,
    output  logic   signed  [15:0]  div_result
);
    
    localparam logic [15:0] MIN_16BIT_VALUE = 16'sh8000;
    localparam logic [15:0] MAX_16BIT_VALUE = 16'sh7FFF;
    
    logic                   quotient_sign;          // Sign of divisor
    logic                   div_by_zero_overflow;
    logic                   mult_overflow;
    logic           [15:0]  recp_rom [0:255];       // Lookup table
    logic           [3:0]   bit_pos;                // Position of leading one
    logic           [7:0]   lookup_index;    
    logic           [15:0]  A_mag;                  // Magnitude of A    
    logic           [15:0]  B_mag;                  // Magnitude of B
    logic           [15:0]  B_mag_norm;             // B normalized
    logic           [15:0]  B_recp;                 // Reciprocal of B
    logic   signed  [15:0]  raw_product;            // Raw product
    logic   signed  [15:0]  scaled_product;         // Scaled product

    initial begin
        $readmemh("lut/recp.mem", recp_rom);
    end
    
    always @(*) begin          
        // Default values
        quotient_sign           =   1'b0;
        div_by_zero_overflow    =   1'b0;
        A_mag                   =   16'b0;  
        B_mag                   =   16'b0;

        // Handle division by 0
        if (B == 16'sd0) begin
            div_by_zero_overflow  = 1'b1;
        end
        
        // Get the sign of the quotient
        quotient_sign = A[15] ^ B[15]; 

        // Get magnitude of A
        if (A[15])
            A_mag = (A == MIN_16BIT_VALUE) ? MAX_16BIT_VALUE : -A;
        else
            A_mag = A;
        
        // Get magnitude of B
        if (B[15])
            B_mag = (B == MIN_16BIT_VALUE) ? MAX_16BIT_VALUE : -B;
        else
            B_mag = B;
    end

    // Get shift amount needed for normalization
    lod my_lod(
        .data_in(B_mag),
        .bit_pos(bit_pos)
    );
    
    always @(*) begin
        // Default values
        B_mag_norm      = 16'b0;
        B_recp          = 16'b0;
        lookup_index    = 8'd0;

        // Normalize magnitude
        if (bit_pos < 4'd8)         // 0 < x < 1
            B_mag_norm = B_mag <<< (4'd8 - bit_pos);
        else if (bit_pos == 4'd8)   // 1 < x < 2
            B_mag_norm = B_mag;
        else if (bit_pos > 4'd8)    // x > 2
            B_mag_norm = B_mag >>> (bit_pos - 4'd8);
        
        // Look up inverse in reciprocal LUT
        lookup_index = B_mag_norm[7:0];
        B_recp = recp_rom[lookup_index];       
    end

    // Wire in multiplication block
    mul my_mul(
        .A(A_mag),
        .B(B_recp),
        .overflow(mult_overflow),
        .mul_result(raw_product)
    );

    always @(*) begin
        // Default values
        scaled_product  = 16'b0;
        overflow        = 1'b0;
        div_result      = 16'b0;

        // Undo bitshift
        if (bit_pos < 4'd8) begin
            scaled_product = raw_product <<< (4'd8 - bit_pos);
        end else if (bit_pos == 4'd8) begin
            scaled_product = raw_product;
        end else if (bit_pos > 4'd8) begin
            scaled_product = raw_product >>> (bit_pos - 4'd8);
        end

        // Handle overflow
        if (div_by_zero_overflow) begin
            div_result = MAX_16BIT_VALUE;
        end else begin
            div_result = quotient_sign ? -scaled_product : scaled_product;
        end  
        
        overflow = mult_overflow | div_by_zero_overflow;     
    end
endmodule

// Fractional bit count: 8 bits
module exp(
    input   logic   signed  [15:0]  x,
    output  logic                   overflow,
    output  logic           [15:0]  exp_result
);

    logic   [15:0] exp_rom [0:1597];

    initial begin
        $readmemh("lut/exp.mem", exp_rom);
    end

    always @(*) begin
        if (x > 16'sd0) begin
            exp_result = 16'h0100;
            overflow = 1'b1;
        end else if (x < -16'sd1597) begin
            exp_result = 16'h0000;
            overflow = 1'b1;
        end else begin
            exp_result = exp_rom[-x];
            overflow = 1'b0;
        end
    end

endmodule

// Q8.8 format is used, so input values should between -128 and 127.99609375
module scalar_alu #(
    parameter int DATA_BITS = 16
)(
    input   logic   signed  [DATA_BITS-1:0]    A,
    input   logic   signed  [DATA_BITS-1:0]    B,
    input   logic           [2:0]               alu_op_mode,
    output  logic                               overflow,
    output  logic   signed  [DATA_BITS-1:0]    alu_result
);
    logic   overflow_add;
    logic   overflow_sub;
    logic   overflow_mul;
    logic   overflow_div;
    logic   overflow_exp;

    logic   signed  [DATA_BITS-1:0]  alu_result_add;
    logic   signed  [DATA_BITS-1:0]  alu_result_sub;
    logic   signed  [DATA_BITS-1:0]  alu_result_mul;
    logic   signed  [DATA_BITS-1:0]  alu_result_div;
    logic   signed  [DATA_BITS-1:0]  alu_result_exp;

    localparam logic [2:0]
        ADD = 3'b000,
        SUB = 3'b001,
        MUL = 3'b010,
        DIV = 3'b011,
        EXP = 3'b100,
        MAX = 3'b101;

    //Wire up arithmetic blocks
    add add0(
        .A(A),
        .B(B),
        .overflow(overflow_add),
        .add_result(alu_result_add)
    );

    sub sub0(
        .A(A),
        .B(B),
        .overflow(overflow_sub),
        .sub_result(alu_result_sub)
    );

    mul mul0(
        .A(A),
        .B(B),
        .overflow(overflow_mul),
        .mul_result(alu_result_mul)
    );

    div div0(
        .A(A),
        .B(B),
        .overflow(overflow_div),
        .div_result(alu_result_div)
    );

    exp exp0(
        .x(B),
        .overflow(overflow_exp),
        .exp_result(alu_result_exp)
    );

    always @(*) begin
        overflow    = 1'b0;
        alu_result  = 16'h00_00;

        case (alu_op_mode)
            ADD: begin
                alu_result = alu_result_add;
                overflow = overflow_add;
            end
            
            SUB: begin
                alu_result = alu_result_sub;
                overflow = overflow_sub;
            end
            
            MUL: begin
                alu_result = alu_result_mul;
                overflow = overflow_mul;
            end
            
            DIV: begin
                alu_result = alu_result_div;
                overflow = overflow_div;
            end

            EXP: begin
                alu_result = alu_result_exp;
                overflow = overflow_exp;
            end

            MAX: begin
                alu_result = (A > B) ? A : B;
            end

            default: begin
                alu_result  = 16'h00_00;
                overflow    = 1'b0;
            end
        endcase
    end
endmodule

module vector_alu #(
    parameter int WARP_SIZE = 4,
    parameter int DATA_BITS = 16
)(
    input   logic signed [WARP_SIZE-1:0][DATA_BITS-1:0] vector_data_A,
    input   logic signed [WARP_SIZE-1:0][DATA_BITS-1:0] vector_data_B,
    
    input   logic [2:0] alu_op_mode,

    output  logic [WARP_SIZE-1:0] overflow_vec,
    output  logic [WARP_SIZE-1:0][DATA_BITS-1:0] vector_alu_result,
    output  logic [DATA_BITS-1:0] reduce_alu_result
);    

    localparam logic [3:0]
        VREDUCE_ADD = 4'b111,
        VREDUCE_MAX = 4'b110;

    // Generate 4 ALUs and exp lookups for per-element operation
    genvar i;
    generate    
        for (i = 0; i < 4; i = i + 1) begin : alu_lane  
            // Generate op modes for ALU
            scalar_alu my_alu_lane(
                // .A(vector_data_A[((i * 16) + 15) : (i * 16)]),
                .A(vector_data_A[i]),
                // .B(vector_data_B[((i * 16) + 15) : (i * 16)]),
                .B(vector_data_B[i]),
                .alu_op_mode(alu_op_mode),
                // .alu_result(vector_alu_result[((i * 16) + 15) : (i * 16)]),
                .alu_result(vector_alu_result[i]),                
                .overflow(overflow_vec[i])
            );
        end
    endgenerate

    // Wires for reduction operations
    logic signed [15:0] reduce_add_temp1, reduce_add_temp2, reduce_add;
    logic signed [15:0] reduce_max_temp1, reduce_max_temp2, reduce_max;
    logic signed [15:0] lane0, lane1, lane2, lane3;

    // assign lane0 = vector_data_B[15:0];
    // assign lane1 = vector_data_B[31:16];
    // assign lane2 = vector_data_B[47:32];
    // assign lane3 = vector_data_B[63:48];

    assign lane0 = vector_data_B[0];
    assign lane1 = vector_data_B[1];
    assign lane2 = vector_data_B[2];
    assign lane3 = vector_data_B[3];

    // VREDUCE_ADD
    add add0(
        .A(lane0),
        .B(lane1),
        .overflow(),
        .add_result(reduce_add_temp1)
    );

    add add1(
        .A(lane2),
        .B(lane3),
        .overflow(),
        .add_result(reduce_add_temp2)
    );

    add add2(
        .A(reduce_add_temp1),
        .B(reduce_add_temp2),
        .overflow(),
        .add_result(reduce_add)
    );

    // Reduction operations
    always @(*) begin
        // VREDUCE_MAX
        reduce_max_temp1 = (lane0 > lane1) ? lane0 : lane1;
        reduce_max_temp2 = (lane3 > lane2) ? lane3 : lane2;
        reduce_max       = (reduce_max_temp1 > reduce_max_temp2) ?
                            reduce_max_temp1 : reduce_max_temp2;
        
        // Define default scalar result to prevent an accidental latch
        reduce_alu_result = 16'h0000;

        // Routing for vector reduction operations
        case(alu_op_mode)
            VREDUCE_ADD: reduce_alu_result = reduce_add;
            VREDUCE_MAX: reduce_alu_result = reduce_max;            
        endcase
    end
endmodule
module sincos_lut #(
    parameter int PHASE_WIDTH = 12, // 12 bits = 4096 addresses
    parameter int DATA_WIDTH = 16
)(
    input  logic clk,
    input  logic [PHASE_WIDTH-1:0] phase_in,
    output logic signed [DATA_WIDTH-1:0] cos_out,
    output logic signed [DATA_WIDTH-1:0] sin_out
);
    // Infer Block RAM for the Lookup Tables
    logic signed [DATA_WIDTH-1:0] cos_rom [0:(1<<PHASE_WIDTH)-1];
    logic signed [DATA_WIDTH-1:0] sin_rom [0:(1<<PHASE_WIDTH)-1];

    // Initialize the BRAM with pre-calculated trigonometry values.
    // You write a simple 10-line Python script using NumPy to calculate 
    // the hex values and save them to these .mem files.
    initial begin
        $readmemh("cos_lut.mem", cos_rom);
        $readmemh("sin_lut.mem", sin_rom);
    end

    // Synchronous read (1 clock cycle latency)
    always_ff @(posedge clk) begin
        cos_out <= cos_rom[phase_in];
        sin_out <= sin_rom[phase_in];
    end
endmodule
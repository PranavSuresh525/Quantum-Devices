`timescale 1ns / 1ps

module tb_qubic_top();

    // =========================================================================
    // Parameters & Signals
    // =========================================================================
    localparam int NUM_SAMPLES    = 8;
    localparam int ADC_WIDTH      = 16;
    localparam int DAC_WIDTH      = 16;
    localparam int PHASE_WIDTH    = 32;
    localparam int AXI_ADDR_WIDTH = 8;
    localparam int AXI_DATA_WIDTH = 32;
    localparam int CMD_ADDR_WIDTH = 12;
    localparam int ENV_ADDR_WIDTH = 12;

    logic                        clk;
    logic                        rst_n;

    // AXI4-Lite Bus Signals
    logic [AXI_ADDR_WIDTH-1:0]   s_axil_awaddr;
    logic                        s_axil_awvalid;
    logic                        s_axil_awready;
    logic [AXI_DATA_WIDTH-1:0]   s_axil_wdata;
    logic [AXI_DATA_WIDTH/8-1:0] s_axil_wstrb;
    logic                        s_axil_wvalid;
    logic                        s_axil_wready;
    logic [1:0]                  s_axil_bresp;
    logic                        s_axil_bvalid;
    logic                        s_axil_bready;

    logic [AXI_ADDR_WIDTH-1:0]   s_axil_araddr;
    logic                        s_axil_arvalid;
    logic                        s_axil_arready;
    logic [AXI_DATA_WIDTH-1:0]   s_axil_rdata;
    logic [1:0]                  s_axil_rresp;
    logic                        s_axil_rvalid;
    logic                        s_axil_rready;

    // High-Speed ADC & DAC Streams
    logic signed [ADC_WIDTH-1:0] adc_data_in [NUM_SAMPLES];
    logic                        adc_valid_in;
    logic signed [DAC_WIDTH-1:0] dac_data_out;
    logic                        dac_valid_out;

    // Cycle & Latency Tracking
    int cycle_timer;
    int accum_done_cycle;
    int recovery_dac_cycle;
    int reflex_latency;

    // =========================================================================
    // Device Under Test: Full QubiC Top-Level (Slow Path + Sequencer + Fast Path)
    // =========================================================================
    qubic_top #(
        .NUM_SAMPLES    (NUM_SAMPLES),
        .ADC_WIDTH      (ADC_WIDTH),
        .DAC_WIDTH      (DAC_WIDTH),
        .PHASE_WIDTH    (PHASE_WIDTH),
        .AXI_ADDR_WIDTH (AXI_ADDR_WIDTH),
        .AXI_DATA_WIDTH (AXI_DATA_WIDTH),
        .CMD_ADDR_WIDTH (CMD_ADDR_WIDTH),
        .ENV_ADDR_WIDTH (ENV_ADDR_WIDTH)
    ) dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .s_axil_awaddr  (s_axil_awaddr),
        .s_axil_awvalid (s_axil_awvalid),
        .s_axil_awready (s_axil_awready),
        .s_axil_wdata   (s_axil_wdata),
        .s_axil_wstrb   (s_axil_wstrb),
        .s_axil_wvalid  (s_axil_wvalid),
        .s_axil_wready  (s_axil_wready),
        .s_axil_bresp   (s_axil_bresp),
        .s_axil_bvalid  (s_axil_bvalid),
        .s_axil_bready  (s_axil_bready),
        .s_axil_araddr  (s_axil_araddr),
        .s_axil_arvalid (s_axil_arvalid),
        .s_axil_arready (s_axil_arready),
        .s_axil_rdata   (s_axil_rdata),
        .s_axil_rresp   (s_axil_rresp),
        .s_axil_rvalid  (s_axil_rvalid),
        .s_axil_rready  (s_axil_rready),
        .adc_data_in    (adc_data_in),
        .adc_valid_in   (adc_valid_in),
        .dac_data_out   (dac_data_out),
        .dac_valid_out  (dac_valid_out)
    );

    // Workaround for Icarus Verilog unpacked-array port limitation so full DSP runs
    // Scalar sample wire for Icarus Verilog force compatibility
    logic signed [ADC_WIDTH-1:0] adc_sample_val;

    `ifdef __ICARUS__
    initial begin
        force dut.u_fast_path.u_dds_mixer.adc_data_in[0] = adc_sample_val;
        force dut.u_fast_path.u_dds_mixer.adc_data_in[1] = adc_sample_val;
        force dut.u_fast_path.u_dds_mixer.adc_data_in[2] = adc_sample_val;
        force dut.u_fast_path.u_dds_mixer.adc_data_in[3] = adc_sample_val;
        force dut.u_fast_path.u_dds_mixer.adc_data_in[4] = adc_sample_val;
        force dut.u_fast_path.u_dds_mixer.adc_data_in[5] = adc_sample_val;
        force dut.u_fast_path.u_dds_mixer.adc_data_in[6] = adc_sample_val;
        force dut.u_fast_path.u_dds_mixer.adc_data_in[7] = adc_sample_val;
    end
    `endif

    // =========================================================================
    // 100 MHz System Clock & Free-Running Cycle Counter
    // =========================================================================
    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) cycle_timer <= 0;
        else        cycle_timer <= cycle_timer + 1;
    end

    // =========================================================================
    // AXI4-Lite Bus Master Tasks (Simulates Host CPU / Python Driver)
    // =========================================================================
    task automatic axil_write(input logic [7:0] addr, input logic [31:0] data);
        begin
            @(posedge clk);
            s_axil_awaddr  <= addr;
            s_axil_awvalid <= 1'b1;
            s_axil_wdata   <= data;
            s_axil_wstrb   <= 4'hF;
            s_axil_wvalid  <= 1'b1;
            s_axil_bready  <= 1'b1;

            wait (s_axil_awready && s_axil_wready);
            @(posedge clk);
            s_axil_awvalid <= 1'b0;
            s_axil_wvalid  <= 1'b0;

            wait (s_axil_bvalid);
            @(posedge clk);
            s_axil_bready  <= 1'b0;
        end
    endtask

    task automatic axil_read(input logic [7:0] addr, output logic [31:0] data);
        begin
            @(posedge clk);
            s_axil_araddr  <= addr;
            s_axil_arvalid <= 1'b1;
            s_axil_rready  <= 1'b1;

            wait (s_axil_arready);
            @(posedge clk);
            s_axil_arvalid <= 1'b0;

            wait (s_axil_rvalid);
            data = s_axil_rdata;
            @(posedge clk);
            s_axil_rready  <= 1'b0;
        end
    endtask

    // Helper: Pack a 128-bit QubiC Instruction & Upload via AXI4-Lite (0x2C..0x3C)
    task automatic upload_qubic_cmd(
        input logic [11:0] cmd_idx,
        input logic [23:0] trig_t,
        input logic [11:0] start_addr,
        input logic [11:0] length,
        input logic [23:0] freq,
        input logic [13:0] phase,
        input logic [7:0]  element,
        input logic [1:0]  dest,
        input logic        cond
    );
        logic [127:0] cmd;
        begin
            cmd = {31'd0, cond, dest, element, phase, freq, length, start_addr, trig_t};
            axil_write(8'h2C, {20'd0, cmd_idx}); // REG_CMD_ADDR
            axil_write(8'h30, cmd[31:0]);        // REG_CMD_W0
            axil_write(8'h34, cmd[63:32]);       // REG_CMD_W1
            axil_write(8'h38, cmd[95:64]);       // REG_CMD_W2
            axil_write(8'h3C, cmd[127:96]);      // REG_CMD_W3 (Commits 128-bit word)
        end
    endtask

    // =========================================================================
    // Dynamic ADC Stimulus:
    //   Shot 1 (shots_completed == 0): Ancilla = -1000 (Clean state |0>)
    //   Shot 2 (shots_completed == 1): Ancilla = +1500 (Bit-flip error |1>)
    // =========================================================================
    always_comb begin
        if (dut.shots_completed == 16'd0)
            adc_sample_val = -16'sd1000;
        else
            adc_sample_val = 16'sd1500;

        for (int k = 0; k < NUM_SAMPLES; k++) begin
            adc_data_in[k] = adc_sample_val;
        end
    end

    // =========================================================================
    // Dynamic ADC Stimulus:
    //   Shot 1 (shots_completed == 0): Ancilla = -1000 (Clean state |0>)
    //   Shot 2 (shots_completed == 1): Ancilla = +1500 (Bit-flip error |1>)
    // =========================================================================
    always_comb begin
        if (dut.shots_completed == 16'd0)
            adc_sample_val = -16'sd1000;
        else
            adc_sample_val = 16'sd1500;

        for (int k = 0; k < NUM_SAMPLES; k++) begin
            adc_data_in[k] = adc_sample_val;
        end
    end

    // Monitor DAC Pulses & Fast-Path Triggers in Real Time
    always @(posedge clk) begin
        if (dut.axis_acc_tvalid) begin
            $display("  [Cycle %0d | Shot %0d] Accumulator Done -> I = %0d, Q = %0d | qubit_state = %0b",
                     cycle_timer, dut.shots_completed + 1,
                     $signed(dut.axis_acc_tdata[63:32]),
                     $signed(dut.axis_acc_tdata[31:0]),
                     dut.qubit_state);
            $display("    DEBUG: adc[0]=%0d | dds_out[0]=%0d | filt_in[0]=%0d | filt_i=%0d",
                     dut.u_fast_path.u_dds_mixer.adc_data_in[0],
                     dut.u_fast_path.u_dds_mixer.mixed_i_out[0],
                     dut.u_fast_path.u_filter_decimator.mixed_i_in[0],
                     dut.u_fast_path.filt_i);
        end
        if (dut.u_fast_path.fsm_sg_valid) begin
            $display("  [Cycle %0d | Shot %0d] Fast-Path FSM Triggered Recovery Pulse!",
                     cycle_timer, dut.shots_completed + 1);
        end
        if (dac_valid_out) begin
            $display("  [Cycle %0d | Shot %0d] DAC Active -> dac_data_out = %0d",
                     cycle_timer, dut.shots_completed + 1, dac_data_out);
        end
    end

    // Track Shot 2 Reflex Latency Non-Blockingly
    always @(posedge clk) begin
        if (dut.shots_completed == 16'd1 && dut.axis_acc_tvalid) begin
            accum_done_cycle <= cycle_timer;
        end
        if (dut.shots_completed == 16'd1 && dac_valid_out && accum_done_cycle > 0 && reflex_latency == 0) begin
            recovery_dac_cycle <= cycle_timer;
            reflex_latency     <= cycle_timer - accum_done_cycle;
        end
    end
    // =========================================================================
    // Main End-to-End Verification Sequence
    // =========================================================================
    logic [31:0] status_word;
    logic [31:0] read_i_raw, read_q_raw, acq_sample;
    logic signed [31:0] measured_i, measured_q;
    int poll_count;

    initial begin
        $dumpfile("qubic_top_sim.vcd");
        $dumpvars(0, tb_qubic_top);

        rst_n            = 1'b0;
        adc_valid_in     = 1'b0;
        accum_done_cycle = 0;
        reflex_latency   = 0;
        s_axil_awaddr    = '0;
        s_axil_awvalid   = 1'b0;
        s_axil_wdata     = '0;
        s_axil_wstrb     = '0;
        s_axil_wvalid    = 1'b0;
        s_axil_bready    = 1'b0;
        s_axil_araddr    = '0;
        s_axil_arvalid   = 1'b0;
        s_axil_rready    = 1'b0;

        #30;
        rst_n = 1'b1;
        #20;
        adc_valid_in = 1'b1;

        $display("=========================================================");
        $display("STEP 1: Slow-Path Upload (Envelopes, Commands & QEC Config)");
        $display("=========================================================");

        // Upload Slot 0: 4-sample Prep Gate Envelope (amp = 10,000)
        axil_write(8'h24, 32'd0);
        axil_write(8'h28, {16'sd10000, 16'sd0});
        axil_write(8'h28, {16'sd10000, 16'sd0});
        axil_write(8'h28, {16'sd10000, 16'sd0});
        axil_write(8'h28, {16'sd10000, 16'sd0});

        // Upload Slot 10: 6-sample Gaussian Recovery Pi-Pulse (peak = 30,000)
        axil_write(8'h24, 32'd10);
        axil_write(8'h28, {16'sd8000,  16'sd0});
        axil_write(8'h28, {16'sd20000, 16'sd0});
        axil_write(8'h28, {16'sd30000, 16'sd0});
        axil_write(8'h28, {16'sd30000, 16'sd0});
        axil_write(8'h28, {16'sd20000, 16'sd0});
        axil_write(8'h28, {16'sd8000,  16'sd0});

        // Upload 128-Bit Command Sequence (2 Commands per Shot)
        upload_qubic_cmd(12'd0, 24'd2,  12'd0, 12'd4, 24'd0, 14'd0, 8'd0, 2'd0, 1'b0);
        upload_qubic_cmd(12'd1, 24'd10, 12'd0, 12'd8, 24'd0, 14'd0, 8'd1, 2'd0, 1'b0);

        // Configure QEC Feedback & Experiment Parameters
        axil_write(8'h08, 32'd2);          // REG_NUM_SHOTS   = 2
        axil_write(8'h0C, 32'd60);         // REG_SHOT_PERIOD = 60 cycles
        axil_write(8'h10, 32'd2);          // REG_CMD_COUNT   = 2
        axil_write(8'h14, 32'sd0);         // REG_STATE_THRESH = 0
        axil_write(8'h18, 32'd20);         // REG_COOLDOWN_CYC = 20 cycles
        axil_write(8'h1C, 32'h0000_000A);  // Recovery pulse slot = 10
        axil_write(8'h4C, 32'd0);          // REG_FB_TX_FREQ
        axil_write(8'h50, 32'd6);          // REG_FB_TX_LEN  = 6 samples

        // Arm Acq Buffer to record DAC trace
        axil_write(8'h20, 32'b0000_0110);

        $display("=========================================================");
        $display("STEP 2: Launching 2-Shot Autonomous Execution");
        $display("=========================================================");

        axil_write(8'h00, 32'b0000_1100); // Clear FIFOs, auto_fb_en = 1
        axil_write(8'h00, 32'b0000_1001); // Start sequencer, auto_fb_en = 1

        // Poll REG_STATUS (0x04) until seq_done (bit 1) == 1 (with timeout)
        status_word = 32'd0;
        poll_count  = 0;
        while (status_word[1] == 1'b0 && poll_count < 200) begin
            axil_read(8'h04, status_word);
            poll_count++;
        end

        $display("=========================================================");
        $display("STEP 3: Post-Run Slow-Path Readout & Latency Report");
        $display("=========================================================");
        $display("  REG_STATUS = 0x%08h (seq_done=%0b, acc_empty=%0b, shots=%0d)",
                 status_word, status_word[1], status_word[2], status_word[31:16]);
        $display("  Shot 2 QEC Reflex Latency : %0d clock cycles (%0d ns)",
                 reflex_latency, reflex_latency * 10);

        // Read Shot 1 and Shot 2 Integrated (I, Q) Pairs from Acc Buffer (0x40 / 0x44)
        for (int s = 1; s <= 2; s++) begin
            axil_read(8'h40, read_i_raw);
            axil_read(8'h44, read_q_raw);
            measured_i = $signed(read_i_raw);
            measured_q = $signed(read_q_raw);
            $display("  Acc Buffer Shot %0d -> I = %0d, Q = %0d  (%s)",
                     s, measured_i, measured_q,
                     (measured_i > 0) ? "ERROR DETECTED -> PI-PULSE FIRED" : "CLEAN -> NO PULSE");
        end

        // Read 3 Samples from Acq Buffer Oscilloscope (0x48)
        for (int idx = 0; idx < 3; idx++) begin
            axil_read(8'h48, acq_sample);
            $display("  Acq Buffer Sample[%0d] = %0d", idx, $signed(acq_sample));
        end

        $display("=========================================================");
        #50;
        $finish;
    end

endmodule
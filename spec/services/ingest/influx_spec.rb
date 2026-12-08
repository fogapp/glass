# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ingest::Influx do
  let(:now) { Time.utc(2026, 12, 8, 12, 0, 3) }

  def read(text, precision: nil) = described_class.read(text, precision: precision, now: now)

  describe ".parse_line" do
    it "reads tags, every field type and the timestamp" do
      line = described_class.parse_line('cpustat,host=fog,object=qemu cpu=0.25,maxcpu=8i,up=true,name="fog vm" 1790000000000000000')
      expect(line).to have_attributes(measurement: "cpustat", tags: { "host" => "fog", "object" => "qemu" },
        fields: { "cpu" => 0.25, "maxcpu" => 8.0, "up" => 1.0 }, ticks: 1_790_000_000_000_000_000)
    end

    it "honours escapes in names, tag values and quoted strings" do
      line = described_class.parse_line('disk\ io,mount=/mnt/a\,b,label=x\=y used\ bytes=1.5e3,note="a \"q\", b=c" 1')
      expect(line).to have_attributes(measurement: "disk io", tags: { "mount" => "/mnt/a,b", "label" => "x=y" },
        fields: { "used bytes" => 1500.0 })
    end

    it "takes a line with no tags and no timestamp" do
      expect(described_class.parse_line("load value=3.25")).to have_attributes(tags: {}, fields: { "value" => 3.25 }, ticks: nil)
    end

    it "refuses what is not line protocol" do
      [ "just-a-name", "m field", "m f=1 notatime", "m f=abc", ",t=1 f=1", "m,t f=1", 'm f="unterminated' ].each do |text|
        expect(described_class.parse_line(text)).to be_nil, text
      end
    end
  end

  describe ".read" do
    it "folds each numeric field into a gauge named measurement.field, per ten-second window" do
      result = read(<<~LINES, precision: "s")
        # a comment
        memory,host=fog,vmid=101 mem=20,maxmem=32 1790000001
        memory,host=fog,vmid=101 mem=22,maxmem=32 1790000004
        memory,host=fog,vmid=101 mem=30,maxmem=32 1790000012
        uptime value=99i 1790000001
      LINES

      records = result.window.records
      expect(result).to have_attributes(skipped: 0, lines: 4)
      expect(records.map { |r| [ r["name"], r["ts"] ] }).to contain_exactly(
        [ "memory.mem", 1_790_000_000 ], [ "memory.maxmem", 1_790_000_000 ], [ "memory.mem", 1_790_000_010 ],
        [ "memory.maxmem", 1_790_000_010 ], [ "uptime", 1_790_000_000 ]
      )
      first = records.find { |r| r["name"] == "memory.mem" && r["ts"] == 1_790_000_000 }
      expect(first).to include("kind" => "gauge", "tags" => { "host" => "fog", "vmid" => "101" },
        "n" => 2, "sum" => 42.0, "min" => 20.0, "max" => 22.0, "last" => 22.0)
    end

    it "reads timestamps in the precision the sender names, and stamps a line without one on arrival" do
      expect(read("m f=1 1790000001000", precision: "ms").window.records.first["ts"]).to eq(1_790_000_000)
      expect(read("m f=1 1790000001", precision: "s").window.records.first["ts"]).to eq(1_790_000_000)
      expect(read("m f=1 1790000001000000000").window.records.first["ts"]).to eq(1_790_000_000)
      expect(read("m f=1").window.records.first["ts"]).to eq(now.to_i - 3)
      # No precision named: the timestamp's size says its unit.
      %w[1790000001 1790000001000 1790000001000000].each do |stamp|
        expect(read("m f=1 #{stamp}").window.records.first["ts"]).to eq(1_790_000_000), stamp
      end
      expect { read("m f=1 1", precision: "fortnights") }.to raise_error(Ingest::Influx::UnknownPrecision)
    end

    it "skips lines it cannot read and keeps the rest" do
      result = read("m f=1\ngarbage\nn g=2")
      expect(result.skipped).to eq(1)
      expect(result.window.records.map { |r| r["name"] }).to contain_exactly("m.f", "n.g")
    end

    it "makes a name Glass keeps of whatever the sender called it" do
      names = read("9lives,a=b temp°C=1\nnet/if rx-bytes=2").window.records.map { |r| r["name"] }
      expect(names).to contain_exactly("m_9lives.temp_C", "net_if.rx-bytes")
    end
  end
end

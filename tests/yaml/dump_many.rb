# Like dump.rb for every *.yaml in a folder, in one process (starting Ruby once, not once per document): NAME.exp is what dump.rb prints,
# and NAME.rberr exists when Psych refuses the document.
require "yaml"
def show(n, ind, out)
  case n
  when Psych::Nodes::Scalar
    out.puts "#{ind}S:#{n.value.bytesize}:#{n.value}"
  when Psych::Nodes::Sequence
    out.puts "#{ind}L"
    n.children.each { |c| show(c, ind + "  ", out) }
  when Psych::Nodes::Mapping
    out.puts "#{ind}M"
    n.children.each_slice(2) { |k, v| out.puts "#{ind} K:#{k.value}"; show(v, ind + "  ", out) }
  end
end
dir = ARGV[0]
Dir.children(dir).select { |f| f.end_with?(".yaml") }.sort.each do |f|
  base = File.join(dir, f.delete_suffix(".yaml"))
  begin
    doc = Psych.parse(File.read(File.join(dir, f)))
    File.open(base + ".exp", "w") do |o|
      if !doc          # an empty document is `nil` or `false`, by the version of Psych; to us it is an empty mapping
        o.puts "M"
      else
        show(doc.root, "", o)
      end
    end
  rescue Exception => e
    File.write(base + ".rberr", e.message)
  end
end

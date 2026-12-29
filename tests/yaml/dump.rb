require "yaml"
def show(n, ind)
  case n
  when Psych::Nodes::Scalar
    puts "#{ind}S:#{n.value.bytesize}:#{n.value}"
  when Psych::Nodes::Sequence
    puts "#{ind}L"
    n.children.each { |c| show(c, ind + "  ") }
  when Psych::Nodes::Mapping
    puts "#{ind}M"
    n.children.each_slice(2) { |k, v| puts "#{ind} K:#{k.value}"; show(v, ind + "  ") }
  end
end
doc = Psych.parse(File.read(ARGV[0]))
if !doc          # an empty document is `nil` or `false`, by the version of Psych; to us it is an empty mapping
  puts "M"
else
  show(doc.root, "")
end

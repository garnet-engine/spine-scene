require "spec"
require "../src/garnet-spine-scene"

alias SS = Garnet::Spine::Scene
alias SC = Garnet::Scene::Components
alias SGC = Garnet::Graphics::Components
alias GG = Garnet::Graphics

it "rejects nonfinite or projective generated affine frames" do
  matrix = Garnet::Math::Mat4.identity
  matrix[0, 1] = Float32::NAN
  expect_raises(ArgumentError, "affine") { SC::Affine.new(matrix) }
  matrix = Garnet::Math::Mat4.identity
  matrix[3, 0] = 1_f32
  expect_raises(ArgumentError, "affine") { SC::Affine.new(matrix) }
end

it "positions persistent socket children using full affine bone and slot frames" do
  frame = Garnet::Math::Mat4.identity
  frame[0, 0] = -2_f32; frame[0, 1] = 0.5_f32
  frame[0, 3] = 10_f32; frame[1, 3] = 20_f32
  pose = Garnet::Spine::Pose.new(GG::Drawing.new([] of GG::DrawingOp), {"hand" => frame}, {"weapon" => "hand"})
  parent, actor, socket, leaf = Array(Garnet::Entity).new(4) { Garnet::Entity.new }
  parent << actor; actor << socket; socket << leaf
  parent << SC::Transform.new(x: 100_f32)
  actor << SC::Transform.new(y: 50_f32)
  socket << SS::Socket.new("weapon", :slot, Garnet::Math::Mat4.identity.translate(3_f32, 4_f32))
  socket << SC::Transform.new(x: 2_f32)
  leaf << SGC::Sprite.new(GG::TextureRegion.new(GG::Drawing.white))
  SS.sync(actor, pose)
  drawing = Garnet::Scene.new.extract(parent)
  draw = drawing[1].as(GG::PrimitiveOp)
  draw.transform.transform(0_f32, 0_f32).should eq({102_f32, 74_f32})
  draw.transform.transform(1_f32, 1_f32).should eq({100.5_f32, 75_f32})
  socket[SS::Socket].name.should eq("weapon")
  actor.children.first.should be(socket)
  expect_raises(Garnet::Spine::Error, "Unknown bone") do
    socket << SS::Socket.new("missing")
    SS.sync(actor, pose)
  end
end

it "publishes copied Spine events and poses on the chosen simulation tick" do
  fixtures = ["#{__DIR__}/../lib/garnet-spine/spec/fixtures", "#{__DIR__}/../../spine/spec/fixtures"].find { |path| Dir.exists?(path) } || "#{__DIR__}/../../spine/spec/fixtures"
  asset = Garnet::Spine::Asset.new(File.read("#{fixtures}/rig.json"), File.read("#{fixtures}/rig.atlas")) do |_page|
    GG::Texture.new(GG::Image.new(8, 8, Bytes.new(256, 255_u8)))
  end
  instance = asset.instantiate
  begin
    instance.play("move", loop: false)
    world = Garnet::World.new
    actor = world.create
    binding = SS::Binding.new(actor, instance)
    events = [] of String
    binding.install(world.schedule) { |event| events << event.name }
    binding.paused = true
    world.schedule.advance(0.5_f32)
    events.should be_empty
    binding.paused = false
    world.schedule.advance(0.5_f32)
    events.should contain("step")
    actor[SGC::Picture].drawing.should_not be_empty
  ensure
    instance.close
    asset.close
  end
end

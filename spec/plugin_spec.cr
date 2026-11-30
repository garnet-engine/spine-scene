require "spec"
require "../src/garnet-spine-scene"

private def plugin_asset
  fixtures = ["#{__DIR__}/../lib/garnet-spine/spec/fixtures", "#{__DIR__}/../../spine/spec/fixtures"].find { |path| Dir.exists?(path) } || "#{__DIR__}/../../spine/spec/fixtures"
  Garnet::Spine::Asset.new(File.read("#{fixtures}/rig.json"), File.read("#{fixtures}/rig.atlas")) do |_page|
    Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(8, 8, Bytes.new(256, 255_u8)))
  end
end

describe Garnet::Spine::Scene::Plugin do
  it "animates every Skeleton component, writes Socket slots and emits events" do
    asset = plugin_asset
    world = Garnet::World.new
    world.add_plugin(Garnet::Spine::Scene::Plugin.new)
    actors = Array(Garnet::Entity).new(3) do
      instance = asset.instantiate
      instance.play("move")
      world.spawn(Garnet::Spine::Scene::Skeleton.new(instance, owned: true))
    end
    hand = world.spawn(Garnet::Spine::Scene::Socket.new("hand"), Garnet::Scene::Components::Pose.new(1, 0), parent: actors[0])
    actors[0][Garnet::Graphics::Components::Picture].drawing.should_not be_empty
    hand[Garnet::Scene::Components::Socket].matrix[0, 3].should be_close(10_f32, 0.01_f32)
    names = [] of String
    world.schedule.add(:render, name: "test.events") do |w, _|
      w.events(Garnet::Spine::Scene::AnimationEvent) { |event| names << event.name }
    end
    world.schedule.systems.map(&.name).should contain("spine.animate")

    paused = actors[1][Garnet::Spine::Scene::Skeleton].instance
    paused.pause
    world.frame(0.5_f32)
    names.should eq(["step", "step"])
    hand[Garnet::Scene::Components::Socket].matrix[0, 3].should be_close(20_f32, 0.01_f32)
    hand[Garnet::Scene::Components::Pose].matrix[0, 3].should eq(1_f32)
    Garnet::Scene.new.world_transform(hand).transform(0_f32, 0_f32)[0].should be_close(21_f32, 0.01_f32)
    paused.time.not_nil!.should eq(Time::Span.zero)

    owned = actors[2][Garnet::Spine::Scene::Skeleton].instance
    world.destroy(actors[2])
    world.frame(0_f32)
    owned.closed?.should be_true
    world.close
    paused.closed?.should be_true
    asset.close
  end

  it "leaves borrowed instances open and republishes after a seek" do
    asset = plugin_asset
    instance = asset.instantiate
    begin
      instance.play("move")
      world = Garnet::World.new
      plugin = world.add_plugin(Garnet::Spine::Scene::Plugin.new)
      actor = world.spawn(Garnet::Spine::Scene::Skeleton.new(instance))
      hand = world.spawn(Garnet::Spine::Scene::Socket.new("hand"), parent: actor)
      plugin.publish(actor)
      instance.pause
      instance.seek(500.milliseconds)
      plugin.publish(actor)
      hand[Garnet::Scene::Components::Socket].matrix[0, 3].should be_close(20_f32, 0.01_f32)
      world.close
      instance.closed?.should be_false
    ensure
      instance.close
      asset.close
    end
  end

  it "mounts declarative Rig components via AssetCache and responds to PlayAnimation events" do
    fixtures = ["#{__DIR__}/../lib/garnet-spine/spec/fixtures", "#{__DIR__}/../../spine/spec/fixtures"].find { |path| Dir.exists?(path) } || "#{__DIR__}/../../spine/spec/fixtures"
    loader = ->(_path : String) : Garnet::Graphics::Texture do
      Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(8, 8, Bytes.new(256, 255_u8)))
    end
    world = Garnet::World.new
    world.add_plugin(Garnet::Spine::Scene::Plugin.new(texture_loader: loader))
    actor = world.spawn(Garnet::Spine::Scene::Rig.new("#{fixtures}/rig.json", "#{fixtures}/rig.atlas", animation: ""))
    actor.has_component?(Garnet::Spine::Scene::Skeleton).should be_true
    actor[Garnet::Graphics::Components::Picture].drawing.should_not be_empty

    names = [] of String
    world.schedule.add(:render, name: "test.rig_events") do |w, _|
      w.events(Garnet::Spine::Scene::AnimationEvent) { |event| names << event.name }
    end

    world.emit(Garnet::Spine::Scene::PlayAnimation.new(actor, "move", loop: false))
    world.frame(0.5_f32)
    names.should eq(["step"])

    instance = actor[Garnet::Spine::Scene::Skeleton].instance
    world.close
    instance.closed?.should be_true
  end
end

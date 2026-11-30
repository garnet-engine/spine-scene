require "garnet-spine"
require "garnet-scene"

module Garnet::Spine::Scene
  # Which skeleton frame a `Socket` follows.
  enum Frame
    Bone
    Slot
  end

  # Attaches a child entity to a bone or slot of its parent skeleton.
  #
  # Place sockets directly under the skeleton entity. Socket children are
  # ordinary game-owned entities; publishing writes their
  # `Scene::Components::Socket` slot, so an authored `Transform` (and a
  # physics `Pose`) still compose with the attachment frame.
  struct Socket < Garnet::Component
    getter name : String, frame : Frame, offset : Garnet::Math::Mat4

    def initialize(@name, @frame = Frame::Bone, @offset = Garnet::Math::Mat4.identity)
    end
  end

  # Drives a Spine instance from an entity. See `Plugin`.
  #
  # The plugin advances the instance each frame, publishes its drawing as the
  # entity's `Graphics::Components::Picture` and its sockets, and emits an
  # `AnimationEvent` per timeline event. With *owned*, removing the component
  # or destroying the entity closes the instance.
  struct Skeleton < Garnet::Component
    getter instance : Instance
    # Whether the plugin closes the instance when the component goes away.
    getter? owned : Bool

    def initialize(@instance : Instance, *, @owned : Bool = false)
    end
  end

  # Declarative Spine rig asset component. When `Plugin` is installed on the
  # `World`, adding a `Rig` automatically loads and caches the `Spine::Asset`,
  # instantiates it, plays *animation*, and attaches an owned `Skeleton`.
  struct Rig < Garnet::Component
    getter json_path : String
    getter atlas_path : String
    getter animation : String
    getter? loop : Bool
    getter skin : String?

    def initialize(@json_path : String, @atlas_path : String, *,
                   @animation : String = "idle", @loop : Bool = true, @skin : String? = nil)
    end
  end

  # World event requesting a Spine `Skeleton` entity to play *animation*
  # (and optionally queue *return_to* as a looping follow-up).
  record PlayAnimation, entity : Garnet::Entity, animation : String,
    loop : Bool = false, return_to : String? = nil

  # World resource caching loaded `Spine::Asset`s across rig entities and
  # releasing them cleanly when the world closes.
  class AssetCache
    alias TextureLoader = Proc(String, Garnet::Graphics::Texture)

    @assets = {} of Tuple(String, String) => Asset
    @texture_loader : TextureLoader?

    def initialize(@texture_loader : TextureLoader? = nil)
    end

    def load(json_path : String, atlas_path : String) : Asset
      key = {json_path, atlas_path}
      if cached = @assets[key]?
        return cached
      end
      loader = @texture_loader || default_texture_loader ||
               raise Error.new("No texture loader available for Spine atlas #{atlas_path}; require garnet-graphics-stb or pass texture_loader:")
      base_dir = File.dirname(atlas_path)
      asset = Asset.new(File.read(json_path), File.read(atlas_path)) do |page|
        loader.call(File.join(base_dir, page.name))
      end
      @assets[key] = asset
    end

    def close : Nil
      @assets.each_value(&.close)
      @assets.clear
    end

    private def default_texture_loader : TextureLoader?
      {% if Garnet::Graphics.has_constant?(:STBDecoder) %}
        decoder = Garnet::Graphics::STBDecoder.new
        ->(path : String) : Garnet::Graphics::Texture do
          Garnet::Graphics::Texture.load(Garnet::Content::FileSource.new(path), decoder)
        end
      {% else %}
        nil
      {% end %}
    end
  end

  # World event for one Spine timeline event crossed by a `Skeleton`.
  record AnimationEvent, entity : Garnet::Entity, event : Spine::Event do
    # The timeline event name.
    def name : String
      event.name
    end
  end

  # Publishes *pose* on *container* and its socket children.
  #
  # The container receives `Graphics::Components::Picture`; each socket child
  # receives a `Scene::Components::Socket` frame. Unknown bone or slot names
  # raise `Spine::Error` before any component changes.
  def self.sync(container : Garnet::Entity, pose : Pose) : Nil
    publish(container, pose, [] of Tuple(Garnet::Entity, Garnet::Math::Mat4))
  end

  # :nodoc:
  # Like `.sync`, reusing *buffer* so per-frame publication does not allocate a list.
  def self.publish(container : Garnet::Entity, pose : Pose, buffer : Array(Tuple(Garnet::Entity, Garnet::Math::Mat4))) : Nil
    raise Error.new("Skeleton container is dead") if container.dead?
    buffer.clear
    container.children.each do |child|
      next if child.dead?
      if socket = child[Socket]?
        matrix = socket.frame.bone? ? pose.bone(socket.name) : pose.slot(socket.name)
        buffer << {child, matrix * socket.offset}
      end
    end
    buffer.each { |(entity, matrix)| entity << Garnet::Scene::Components::Socket.new(matrix) }
    buffer.clear
    container << Garnet::Graphics::Components::Picture.new(pose.drawing)
  end

  # Animates every `Skeleton` entity in a world.
  #
  # ```
  # world.add_plugin(Garnet::Spine::Scene::Plugin.new)
  # instance = asset.instantiate
  # instance.play("walk", loop: true)
  # hero = world.spawn(Garnet::Spine::Scene::Skeleton.new(instance, owned: true), transform)
  # ```
  #
  # The `"spine.animate"` system runs in `PostUpdate` (configurable) and
  # skips paused or closed instances. Read `AnimationEvent`s from a later
  # phase or the next frame's systems.
  class Plugin
    include Garnet::Plugin

    @buffer = [] of Tuple(Garnet::Entity, Garnet::Math::Mat4)
    @texture_loader : AssetCache::TextureLoader?
    @cache : AssetCache? = nil

    def initialize(*, @phase : Garnet::Schedule::Phase = :post_update, @order : Int32 = 0,
                   @texture_loader : AssetCache::TextureLoader? = nil)
    end

    def build(world : Garnet::World) : Nil
      cache = world.resource(AssetCache) { AssetCache.new(@texture_loader) }
      @cache = cache
      world.on_add(Rig) { |entity, rig| mount_rig(entity, rig, cache) }
      world.on_add(Skeleton) { |entity, skeleton| publish_skeleton(entity, skeleton) }
      world.on_remove(Skeleton) { |_, skeleton| release(skeleton) }
      world.on_add(Socket) do |entity, _|
        if (parent = entity.parent) && (skeleton = parent[Skeleton]?)
          publish_skeleton(parent, skeleton)
        end
      end
      world.query(Rig) { |entity, rig| mount_rig(entity, rig, cache) }
      world.query(Skeleton) { |entity, skeleton| publish_skeleton(entity, skeleton) }
      world.schedule.add(@phase, @order - 1, name: "spine.commands") do |w, _|
        w.events(PlayAnimation) do |cmd|
          next if cmd.entity.dead?
          if skel = cmd.entity[Skeleton]?
            next if skel.instance.closed?
            skel.instance.play(cmd.animation, loop: cmd.loop)
            if ret = cmd.return_to
              skel.instance.play(ret, loop: true, queue: true)
            end
          end
        end
      end
      world.schedule.add(@phase, @order, name: "spine.animate") { |w, seconds| animate(w, seconds) }
    end

    private def mount_rig(entity : Garnet::Entity, rig : Rig, cache : AssetCache) : Nil
      return if entity.dead? || entity.has_component?(Skeleton)
      asset = cache.load(rig.json_path, rig.atlas_path)
      instance = asset.instantiate
      if skin = rig.skin
        instance.skin = skin
      end
      instance.play(rig.animation, loop: rig.loop?) unless rig.animation.empty?
      entity << Skeleton.new(instance, owned: true)
    end

    # Advances and publishes every unpaused skeleton by *seconds*.
    def animate(world : Garnet::World, seconds : Float32) : Nil
      delta = seconds.to_f64.seconds
      world.query(Skeleton) do |entity, skeleton|
        instance = skeleton.instance
        next if instance.closed? || instance.paused?
        events = instance.advance(delta)
        Scene.publish(entity, instance.snapshot, @buffer)
        events.each { |event| world.emit(AnimationEvent.new(entity, event)) }
      end
    end

    # Republishes *entity*'s current pose, for example after `Instance#seek`
    # or a procedural edit while paused.
    def publish(entity : Garnet::Entity) : Nil
      publish_skeleton(entity, entity[Skeleton])
    end

    private def publish_skeleton(entity : Garnet::Entity, skeleton : Skeleton) : Nil
      Scene.publish(entity, skeleton.instance.snapshot, @buffer) unless skeleton.instance.closed? || entity.dead?
    end

    private def release(skeleton : Skeleton) : Nil
      skeleton.instance.close if skeleton.owned? && !skeleton.instance.closed?
    end

    def close(world : Garnet::World) : Nil
      world.query(Skeleton) { |_, skeleton| release(skeleton) }
      if cache = @cache
        cache.close
        world.remove_resource(AssetCache) if world.resource?(AssetCache).same?(cache)
        @cache = nil
      end
    end
  end

  # Drives one instance for one entity.
  #
  # DEPRECATED: Add a `Skeleton` component and install `Plugin` instead. One
  # plugin system animates every skeleton without a registration per entity.
  class Binding
    # Holds the playhead in addition to `Instance#paused?`.
    property? paused = false

    def initialize(@entity : Entity, @instance : Instance)
      publish
    end

    # Publishes the instance's current pose without advancing.
    def publish : Nil
      Scene.sync(@entity, @instance.snapshot)
    end

    # Advances by *delta*, publishes, and returns the crossed events.
    def advance(delta : Time::Span) : Array(Event)
      return [] of Event if paused? || @entity.dead? || @instance.closed?
      events = @instance.advance(delta)
      publish
      events
    end

    @[Deprecated("Pass the delta as a `Time::Span`.")]
    def advance(seconds : Float32) : Array(Event)
      advance(seconds.to_f64.seconds)
    end

    # Registers a system advancing this binding in *phase*.
    def install(schedule : Schedule, phase : Schedule::Phase = :update, order : Int32 = 0)
      schedule.add(phase, order) { |_, seconds| advance(seconds.to_f64.seconds) }
    end

    # :ditto:
    def install(schedule : Schedule, phase : Schedule::Phase = :update, order : Int32 = 0, &on_event : Event ->)
      schedule.add(phase, order) { |_, seconds| advance(seconds.to_f64.seconds).each(&on_event) }
    end
  end
end

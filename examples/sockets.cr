require "garnet-spine-scene"
require "garnet-vector"
require "garnet-platform-glfw"
require "garnet-renderer-gl"

alias G = Garnet::Graphics
alias SP = Garnet::Spine
alias C = G::Components
alias S = Garnet::Scene::Components

# Fully authored fixture: no editor or image decoder required. Substitute your
# own Spine 4.2 JSON, atlas text, and explicit page resolver for a real export.
asset = SP::Asset.new(File.read("#{__DIR__}/../../spine/spec/fixtures/rig.json"),
  File.read("#{__DIR__}/../../spine/spec/fixtures/rig.atlas")) do |page|
  G::Texture.new(G::Image.new(page.width, page.height, Bytes.new(page.width*page.height*4, 255_u8)))
end
instance = asset.instantiate
instance.play("move", loop: true)
root = Garnet::Entity.new
root << S::Transform.new(x: 140_f32, y: 250_f32, scale_x: 6_f32, scale_y: -6_f32)
socket = Garnet::Entity.new
socket << SP::Scene::Socket.new("image", :slot)
socket << C::Drawable.new(Garnet::Vector::Shape.new(Garnet::Vector::Path.circle(0, 0, 1),
  Garnet::Color.new(1_f32, 0.1_f32, 0.05_f32, 1_f32)))
root << socket
scene = Garnet::Scene.new
frames = 0
smoke = ENV["GARNET_SPINE_SMOKE"]? == "1"
begin
  Garnet::Platform::GLFWHost.open(640, 400, "Garnet • Spine 4.2 sockets") do |host|
    renderer = Garnet::OpenGL::Renderer.new
    begin
      previous = Time.instant
      until host.closed?
        host.poll_events
        break if host.closed?
        now = Time.instant
        delta = smoke ? 1_f32/30 : (now - previous).total_seconds.to_f32
        previous = now
        instance.advance(delta.to_f64.seconds).each { |event| puts "#{event.name}: #{event.int_value}" }
        SP::Scene.sync(root, instance.snapshot)
        width, height = host.framebuffer_size
        logical_width, logical_height = host.window.size
        if width > 0 && height > 0 && logical_width > 0 && logical_height > 0
          drawing = G::Drawing.record do |canvas|
            canvas.scale(width.to_f32/logical_width, height.to_f32/logical_height)
            canvas.draw(scene.extract(root))
          end
          image = renderer.render(drawing, G::RenderTarget.new(width, height))
          renderer.present(image, width, height)
          host.swap_buffers
          renderer.collect
          frames += 1
        end
        break if smoke && frames >= 16
      end
      puts "Presented #{frames} Spine frames"
    ensure
      renderer.close
    end
  end
ensure
  instance.close
  asset.close
end

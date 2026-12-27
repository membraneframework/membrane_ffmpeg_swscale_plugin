defmodule Membrane.FFmpeg.SWScale.Converter.PixelFormatConvertingTest do
  use ExUnit.Case

  import Membrane.ChildrenSpec
  import Membrane.Testing.Assertions

  alias Membrane.{Buffer, RawVideo}
  alias Membrane.FFmpeg.SWScale
  alias Membrane.Testing.Pipeline

  test "SWScale.Converter can convert a single frame from RGB to I420" do
    input_stream_format = %RawVideo{
      framerate: {30, 1},
      aligned: true,
      width: 6,
      height: 4,
      pixel_format: :RGB
    }

    pixels_count = input_stream_format.width * input_stream_format.height

    rgb_input = <<0::8, 0::8, 0::8>> |> String.duplicate(pixels_count)

    i420_output =
      [
        # Y=16, Cb=128, Cr=128 the values for black according to proposal ITU 709 (Rec 709 or BT.709) and ITU 601 (HD and SD).
        # https://en.wikipedia.org/wiki/Rec._709#Digital_representation
        <<16::8>> |> String.duplicate(pixels_count),
        <<128::8>> |> String.duplicate(pixels_count |> div(4)),
        <<128::8>> |> String.duplicate(pixels_count |> div(4))
      ]
      |> Enum.join()

    assert {[], state} =
             SWScale.Converter.handle_init(nil, %SWScale.Converter{format: :I420})

    assert {[stream_format: {:output, %RawVideo{pixel_format: :I420}}], state} =
             SWScale.Converter.handle_stream_format(:input, input_stream_format, nil, state)

    handle_buffer_ctx = %{pads: %{input: %{stream_format: %{pixel_format: :RGB}}}}

    assert {[buffer: {:output, %Buffer{payload: output}}], _state} =
             SWScale.Converter.handle_buffer(
               :input,
               %Buffer{payload: rgb_input},
               handle_buffer_ctx,
               state
             )

    assert bit_size(output) == pixels_count * 12
    assert output == i420_output
  end

  test "SWScale.Converter can convert between I420_10LE and I420" do
    # flat planes: Y=100, Cb=90, Cr=200, which are 4 times as big in 10 bits
    i420 = i420_frame(8, 100, 90, 200)
    i420_10le = i420_frame(16, 400, 360, 800)

    assert convert(i420_10le, :I420_10LE, format: :I420) == i420
    assert convert(i420, :I420, format: :I420_10LE) == i420_10le
  end

  test "SWScale.Converter can scale I420_10LE" do
    output = convert(i420_frame(16, 400, 360, 800), :I420_10LE, output_width: 32, format: :I420)

    # 16x8 scaled to 32x16
    assert byte_size(output) == div(32 * 16 * 3, 2)
    assert <<100, _rest::binary>> = output
  end

  defp i420_frame(bits, y, cb, cr) do
    for {value, count} <- [{y, 16 * 8}, {cb, 8 * 4}, {cr, 8 * 4}], into: <<>> do
      String.duplicate(<<value::little-size(bits)>>, count)
    end
  end

  defp convert(payload, pixel_format, options) do
    stream_format = %RawVideo{
      framerate: {30, 1},
      aligned: true,
      width: 16,
      height: 8,
      pixel_format: pixel_format
    }

    {[], state} = SWScale.Converter.handle_init(nil, struct!(SWScale.Converter, options))

    {[stream_format: _format], state} =
      SWScale.Converter.handle_stream_format(:input, stream_format, nil, state)

    ctx = %{pads: %{input: %{stream_format: stream_format}}}

    {[buffer: {:output, %Buffer{payload: output}}], _state} =
      SWScale.Converter.handle_buffer(:input, %Buffer{payload: payload}, ctx, state)

    output
  end

  @tag :tmp_dir
  test "integration test", %{tmp_dir: tmp_dir} do
    output_path = Path.join(tmp_dir, "output-rgb-10-400x400.raw")
    reference_path = "../fixtures/output-rgb-10-400x400.raw" |> Path.expand(__DIR__)
    input_path = "../fixtures/input-10-400x400.raw" |> Path.expand(__DIR__)

    pipeline =
      Pipeline.start_link_supervised!(
        spec:
          child(:source, %Membrane.File.Source{location: input_path})
          |> child(:parser, %Membrane.RawVideo.Parser{
            pixel_format: :I420,
            width: 400,
            height: 400
          })
          |> child(:converter, %SWScale.Converter{format: :RGB})
          |> child(:sink, %Membrane.File.Sink{location: output_path})
      )

    assert_end_of_stream(pipeline, :sink)

    Pipeline.terminate(pipeline)

    assert File.exists?(output_path)
    assert File.read!(output_path) == File.read!(reference_path)
  end
end

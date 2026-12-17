using System.Runtime.InteropServices;

namespace Ten4;

/// <summary>
/// Thin binding to OpenVINO's C API (openvino_c.dll, shipped by the OpenVINO.runtime.win NuGet package).
/// Only the calls the Parakeet pipeline needs. Uses the non-variadic *_props/set_properties entry points,
/// which work the same on win-x64 and macOS arm64 (the Check project runs this on the Mac's CPU).
/// </summary>
public static unsafe class OpenVino
{
    const string Lib = "openvino_c";

    public enum ElementType { F16 = 3, F32 = 4, I32 = 9, I64 = 10 }

    [StructLayout(LayoutKind.Sequential)] struct Shape { public long Rank; public long* Dims; }
    [StructLayout(LayoutKind.Sequential)] struct Dimension { public long Min, Max; }
    [StructLayout(LayoutKind.Sequential)] struct PartialShape { public Dimension Rank; public Dimension* Dims; }
    [StructLayout(LayoutKind.Sequential)] struct Devices { public IntPtr* Names; public nuint Size; }
    [StructLayout(LayoutKind.Sequential)] struct Version { public IntPtr BuildNumber, Description; }
    [StructLayout(LayoutKind.Sequential)] struct Property { public IntPtr Key, Value; }

    [DllImport(Lib)] static extern int ov_get_openvino_version(Version* v);
    [DllImport(Lib)] static extern void ov_version_free(Version* v);
    [DllImport(Lib)] static extern IntPtr ov_get_last_err_msg();
    [DllImport(Lib)] static extern void ov_free(IntPtr p);
    [DllImport(Lib)] static extern int ov_core_create(out IntPtr core);
    [DllImport(Lib)] static extern void ov_core_free(IntPtr core);
    [DllImport(Lib)] static extern int ov_core_get_available_devices(IntPtr core, Devices* d);
    [DllImport(Lib)] static extern void ov_available_devices_free(Devices* d);
    [DllImport(Lib)] static extern int ov_core_get_property(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string device,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string key, out IntPtr value);
    [DllImport(Lib)] static extern int ov_core_set_properties(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string? device,
        nuint count, Property* props);
    [DllImport(Lib)] static extern int ov_core_read_model(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string path,
        IntPtr bin, out IntPtr model);
    [DllImport(Lib, CharSet = CharSet.Unicode)] static extern int ov_core_read_model_unicode(IntPtr core, string path,
        IntPtr bin, out IntPtr model);
    [DllImport(Lib)] static extern void ov_model_free(IntPtr model);
    [DllImport(Lib)] static extern int ov_model_inputs_size(IntPtr model, out nuint n);
    [DllImport(Lib)] static extern int ov_model_const_input_by_index(IntPtr model, nuint i, out IntPtr port);
    [DllImport(Lib)] static extern int ov_model_reshape(IntPtr model, IntPtr* names, PartialShape* shapes, nuint n);
    [DllImport(Lib)] static extern int ov_core_compile_model_props(IntPtr core, IntPtr model,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string device, nuint count, Property* props, out IntPtr compiled);
    [DllImport(Lib)] static extern void ov_compiled_model_free(IntPtr compiled);
    [DllImport(Lib)] static extern int ov_compiled_model_inputs_size(IntPtr compiled, out nuint n);
    [DllImport(Lib)] static extern int ov_compiled_model_outputs_size(IntPtr compiled, out nuint n);
    [DllImport(Lib)] static extern int ov_compiled_model_input_by_index(IntPtr compiled, nuint i, out IntPtr port);
    [DllImport(Lib)] static extern int ov_compiled_model_output_by_index(IntPtr compiled, nuint i, out IntPtr port);
    [DllImport(Lib)] static extern int ov_compiled_model_input_by_name(IntPtr compiled, [MarshalAs(UnmanagedType.LPUTF8Str)] string name, out IntPtr port);
    [DllImport(Lib)] static extern int ov_compiled_model_output_by_name(IntPtr compiled, [MarshalAs(UnmanagedType.LPUTF8Str)] string name, out IntPtr port);
    [DllImport(Lib)] static extern int ov_compiled_model_create_infer_request(IntPtr compiled, out IntPtr request);
    [DllImport(Lib)] static extern int ov_port_get_any_name(IntPtr port, out IntPtr name);
    [DllImport(Lib)] static extern int ov_port_get_element_type(IntPtr port, out ElementType type);
    [DllImport(Lib)] static extern int ov_port_get_partial_shape(IntPtr port, PartialShape* shape);
    [DllImport(Lib)] static extern void ov_partial_shape_free(PartialShape* shape);
    [DllImport(Lib)] static extern void ov_output_const_port_free(IntPtr port);
    [DllImport(Lib)] static extern int ov_tensor_create(ElementType type, Shape shape, out IntPtr tensor);
    [DllImport(Lib)] static extern int ov_tensor_data(IntPtr tensor, out IntPtr data);
    [DllImport(Lib)] static extern int ov_tensor_get_shape(IntPtr tensor, Shape* shape);
    [DllImport(Lib)] static extern int ov_tensor_get_element_type(IntPtr tensor, out ElementType type);
    [DllImport(Lib)] static extern int ov_shape_free(Shape* shape);
    [DllImport(Lib)] static extern void ov_tensor_free(IntPtr tensor);
    [DllImport(Lib)] static extern int ov_infer_request_set_input_tensor_by_index(IntPtr request, nuint i, IntPtr tensor);
    [DllImport(Lib)] static extern int ov_infer_request_get_output_tensor_by_index(IntPtr request, nuint i, out IntPtr tensor);
    [DllImport(Lib)] static extern int ov_infer_request_infer(IntPtr request);
    [DllImport(Lib)] static extern void ov_infer_request_free(IntPtr request);

    static void Check(int status, string what)
    {
        if (status == 0) return;
        var detail = Marshal.PtrToStringUTF8(ov_get_last_err_msg())?.Trim();
        throw new Ten4Exception($"OpenVINO {what} failed ({status}){(string.IsNullOrEmpty(detail) ? "" : ": " + detail)}");
    }

    /// "2026.4.1-…", or null when the OpenVINO libraries aren't next to the app (e.g. the Mac check without them).
    public static string? RuntimeVersion()
    {
        try
        {
            Version v;
            if (ov_get_openvino_version(&v) != 0) return null;
            var s = Marshal.PtrToStringUTF8(v.BuildNumber);
            ov_version_free(&v);
            return s;
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException) { return null; }
    }

    public sealed class Core : IDisposable
    {
        internal IntPtr Handle;

        public Core() => Check(ov_core_create(out Handle), "core create");

        public List<string> Devices()
        {
            Devices d;
            Check(ov_core_get_available_devices(Handle, &d), "device list");
            try
            {
                var list = new List<string>();
                for (nuint i = 0; i < d.Size; i++) list.Add(Marshal.PtrToStringUTF8(d.Names[i]) ?? "");
                return list;
            }
            finally { ov_available_devices_free(&d); }
        }

        /// "Intel(R) AI Boost" for the NPU, etc. Null if the device doesn't answer.
        public string? FullName(string device)
        {
            if (ov_core_get_property(Handle, device, "FULL_DEVICE_NAME", out var p) != 0) return null;
            try { return Marshal.PtrToStringUTF8(p); }
            finally { ov_free(p); }
        }

        public void SetProperties(string? device, params (string Key, string Value)[] props)
        {
            var strings = new List<IntPtr>();
            try
            {
                var arr = stackalloc Property[props.Length];
                for (int i = 0; i < props.Length; i++)
                {
                    arr[i].Key = Marshal.StringToCoTaskMemUTF8(props[i].Key);
                    arr[i].Value = Marshal.StringToCoTaskMemUTF8(props[i].Value);
                    strings.Add(arr[i].Key);
                    strings.Add(arr[i].Value);
                }
                Check(ov_core_set_properties(Handle, device, (nuint)props.Length, arr), $"set {string.Join(",", props.Select(p => p.Key))}");
            }
            finally { strings.ForEach(Marshal.FreeCoTaskMem); }
        }

        public Model ReadModel(string path)
        {
            IntPtr m;
            Check(OperatingSystem.IsWindows() ? ov_core_read_model_unicode(Handle, path, IntPtr.Zero, out m)
                                              : ov_core_read_model(Handle, path, IntPtr.Zero, out m), $"read {Path.GetFileName(path)}");
            return new Model(m);
        }

        public CompiledModel Compile(Model model, string device, string what)
        {
            Check(ov_core_compile_model_props(Handle, model.Handle, device, 0, null, out var c), $"compile {what} on {device}");
            return new CompiledModel(c);
        }

        public void Dispose()
        {
            if (Handle != IntPtr.Zero) ov_core_free(Handle);
            Handle = IntPtr.Zero;
        }
    }

    public sealed class Model : IDisposable
    {
        internal IntPtr Handle;
        internal Model(IntPtr h) => Handle = h;

        /// Input names and shapes (-1 = dynamic dimension).
        public List<(string Name, long[] Dims)> Inputs()
        {
            Check(ov_model_inputs_size(Handle, out var n), "inputs size");
            var list = new List<(string, long[])>();
            for (nuint i = 0; i < n; i++)
            {
                Check(ov_model_const_input_by_index(Handle, i, out var port), "input port");
                try { list.Add((PortName(port), PortDims(port))); }
                finally { ov_output_const_port_free(port); }
            }
            return list;
        }

        /// Pins every listed input to a fixed shape (the NPU only compiles static shapes).
        public void Reshape(IReadOnlyList<(string Name, long[] Dims)> inputs)
        {
            var names = stackalloc IntPtr[inputs.Count];
            new Span<IntPtr>(names, inputs.Count).Clear();
            var shapes = stackalloc PartialShape[inputs.Count];
            var dims = new List<IntPtr>(inputs.Count);
            try
            {
                for (int i = 0; i < inputs.Count; i++)
                {
                    ArgumentNullException.ThrowIfNull(inputs[i].Dims);
                    names[i] = Marshal.StringToCoTaskMemUTF8(inputs[i].Name);
                    var d = (Dimension*)Marshal.AllocCoTaskMem(checked(sizeof(Dimension) * inputs[i].Dims.Length));
                    dims.Add((IntPtr)d);
                    for (int k = 0; k < inputs[i].Dims.Length; k++) d[k] = new Dimension { Min = inputs[i].Dims[k], Max = inputs[i].Dims[k] };
                    shapes[i] = new PartialShape { Rank = new Dimension { Min = inputs[i].Dims.Length, Max = inputs[i].Dims.Length }, Dims = d };
                }
                Check(ov_model_reshape(Handle, names, shapes, (nuint)inputs.Count), "reshape");
            }
            finally
            {
                for (int i = 0; i < inputs.Count; i++) Marshal.FreeCoTaskMem(names[i]);
                dims.ForEach(Marshal.FreeCoTaskMem);
            }
        }

        public void Dispose()
        {
            if (Handle != IntPtr.Zero) ov_model_free(Handle);
            Handle = IntPtr.Zero;
        }
    }

    public sealed record PortInfo(string Name, ElementType Type, long[] Dims);

    public sealed class CompiledModel : IDisposable
    {
        internal IntPtr Handle;
        public IReadOnlyList<PortInfo> Inputs { get; }
        public IReadOnlyList<PortInfo> Outputs { get; }

        internal CompiledModel(IntPtr h)
        {
            Handle = h;
            try
            {
                Inputs = Ports(ov_compiled_model_inputs_size, ov_compiled_model_input_by_index);
                Outputs = Ports(ov_compiled_model_outputs_size, ov_compiled_model_output_by_index);
            }
            catch
            {
                Dispose();  // the caller never gets this object to free
                throw;
            }
        }

        delegate int SizeFn(IntPtr c, out nuint n);
        delegate int PortFn(IntPtr c, nuint i, out IntPtr p);

        List<PortInfo> Ports(SizeFn size, PortFn get)
        {
            Check(size(Handle, out var n), "ports size");
            var list = new List<PortInfo>();
            for (nuint i = 0; i < n; i++)
            {
                Check(get(Handle, i, out var port), "port");
                try
                {
                    Check(ov_port_get_element_type(port, out var t), "port type");
                    list.Add(new PortInfo(PortName(port), t, PortDims(port)));
                }
                finally { ov_output_const_port_free(port); }
            }
            return list;
        }

        public int InputIndex(string name) => Index(Inputs, name, ov_compiled_model_input_by_name);
        public int OutputIndex(string name) => Index(Outputs, name, ov_compiled_model_output_by_name);

        delegate int ByNameFn(IntPtr c, string name, out IntPtr p);

        /// A port can carry several tensor names and any_name returns just one, so when the listed name
        /// doesn't match, ask OpenVINO for the port by name and match it by the name it reports.
        int Index(IReadOnlyList<PortInfo> ports, string name, ByNameFn byName)
        {
            for (int i = 0; i < ports.Count; i++)
                if (ports[i].Name == name || ports[i].Name.StartsWith(name + "/", StringComparison.Ordinal)) return i;
            if (byName(Handle, name, out var port) == 0)
            {
                var any = PortName(port);
                ov_output_const_port_free(port);
                for (int i = 0; i < ports.Count; i++) if (ports[i].Name == any) return i;
            }
            throw new Ten4Exception($"Model has no port named {name} (has {string.Join(", ", ports.Select(p => p.Name))})");
        }

        public InferRequest CreateRequest()
        {
            Check(ov_compiled_model_create_infer_request(Handle, out var r), "create infer request");
            return new InferRequest(r);
        }

        public void Dispose()
        {
            if (Handle != IntPtr.Zero) ov_compiled_model_free(Handle);
            Handle = IntPtr.Zero;
        }
    }

    public sealed class InferRequest : IDisposable
    {
        IntPtr handle;
        internal InferRequest(IntPtr h) => handle = h;

        /// Copies data into a fresh tensor of the given type and shape and binds it to input i.
        public void SetInput<T>(int i, ElementType type, ReadOnlySpan<T> data, params long[] dims) where T : unmanaged
        {
            // The copy below writes into OpenVINO's buffer: refuse anything that doesn't fill it exactly.
            var count = dims.Aggregate(1L, (a, b) => a * b);
            if (data.Length != count || sizeof(T) != ElementSize(type))
                throw new Ten4Exception($"input {i}: {data.Length} × {sizeof(T)} bytes doesn't fit a {type} tensor of [{string.Join("x", dims)}]");
            var tensor = NewTensor(type, dims);
            try
            {
                Check(ov_tensor_data(tensor, out var p), "tensor data");
                data.CopyTo(new Span<T>((void*)p, data.Length));
                Check(ov_infer_request_set_input_tensor_by_index(handle, (nuint)i, tensor), $"set input {i}");
            }
            finally { ov_tensor_free(tensor); }  // the request keeps its own reference
        }

        /// A length/token scalar or vector input, in whichever integer type the model wants.
        public void SetIntInput(int i, ElementType type, long value, params long[] dims)
        {
            if (type == ElementType.I64) SetInput<long>(i, type, new[] { value }, dims);
            else SetInput<int>(i, ElementType.I32, new[] { (int)value }, dims);
        }

        public void Infer() => Check(ov_infer_request_infer(handle), "infer");

        /// Output i as floats (f16 outputs are widened) plus its shape.
        public (float[] Data, long[] Dims) OutputFloats(int i)
        {
            Check(ov_infer_request_get_output_tensor_by_index(handle, (nuint)i, out var t), $"get output {i}");
            try
            {
                var dims = TensorDims(t);
                long n = dims.Aggregate(1L, (a, b) => a * b);
                Check(ov_tensor_get_element_type(t, out var type), "output type");
                Check(ov_tensor_data(t, out var p), "output data");
                var result = new float[n];
                if (type == ElementType.F32) new ReadOnlySpan<float>((void*)p, (int)n).CopyTo(result);
                else if (type == ElementType.F16) { var h = new ReadOnlySpan<Half>((void*)p, (int)n); for (int k = 0; k < n; k++) result[k] = (float)h[k]; }
                else throw new Ten4Exception($"Output {i} is {type}, expected a float tensor");
                return (result, dims);
            }
            finally { ov_tensor_free(t); }
        }

        public long OutputInt(int i)
        {
            Check(ov_infer_request_get_output_tensor_by_index(handle, (nuint)i, out var t), $"get output {i}");
            try
            {
                Check(ov_tensor_get_element_type(t, out var type), "output type");
                Check(ov_tensor_data(t, out var p), "output data");
                return type switch
                {
                    ElementType.I64 => *(long*)p,
                    ElementType.I32 => *(int*)p,
                    _ => throw new Ten4Exception($"Output {i} is {type}, expected an integer"),
                };
            }
            finally { ov_tensor_free(t); }
        }

        public void Dispose()
        {
            if (handle != IntPtr.Zero) ov_infer_request_free(handle);
            handle = IntPtr.Zero;
        }
    }

    static IntPtr NewTensor(ElementType type, long[] dims)
    {
        fixed (long* d = dims)
        {
            Check(ov_tensor_create(type, new Shape { Rank = dims.Length, Dims = d }, out var t), "tensor create");
            return t;
        }
    }

    static int ElementSize(ElementType t) => t switch
    {
        ElementType.F16 => 2,
        ElementType.F32 or ElementType.I32 => 4,
        ElementType.I64 => 8,
        _ => throw new Ten4Exception($"unsupported element type {t}"),
    };

    static long[] TensorDims(IntPtr t)
    {
        Shape s;
        Check(ov_tensor_get_shape(t, &s), "tensor shape");
        try
        {
            var dims = new long[s.Rank];
            for (int k = 0; k < s.Rank; k++) dims[k] = s.Dims[k];
            return dims;
        }
        finally { ov_shape_free(&s); }
    }

    static string PortName(IntPtr port)
    {
        if (ov_port_get_any_name(port, out var p) != 0) return "";
        var s = Marshal.PtrToStringUTF8(p) ?? "";
        ov_free(p);
        return s;
    }

    static long[] PortDims(IntPtr port)
    {
        PartialShape ps;
        Check(ov_port_get_partial_shape(port, &ps), "port shape");
        try
        {
            if (ps.Rank.Min != ps.Rank.Max) return Array.Empty<long>();  // dynamic rank
            var dims = new long[ps.Rank.Min];
            for (int k = 0; k < dims.Length; k++) dims[k] = ps.Dims[k].Min == ps.Dims[k].Max ? ps.Dims[k].Min : -1;
            return dims;
        }
        finally { ov_partial_shape_free(&ps); }
    }
}

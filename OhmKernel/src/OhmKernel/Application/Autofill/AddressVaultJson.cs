using System.Text.Json.Serialization;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, RespectNullableAnnotations = true)]
[JsonSerializable(typeof(AddressRecord))]
internal sealed partial class AddressVaultJson : JsonSerializerContext;

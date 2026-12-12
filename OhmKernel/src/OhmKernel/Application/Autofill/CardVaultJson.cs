using System.Text.Json.Serialization;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, RespectNullableAnnotations = true)]
[JsonSerializable(typeof(CardRecord))]
internal sealed partial class CardVaultJson : JsonSerializerContext;
